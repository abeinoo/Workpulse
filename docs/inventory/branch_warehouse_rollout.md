# Branch warehouse rollout — classification and backfill runbook

> **Superseded in part (2026-12-03, Locations redesign —
> `docs/architecture/location-warehouse-association.md`).** A location no longer gets a warehouse: creation,
> update and reactivation never provision one, and deletion never deletes one. **Steps 4 and 5 (the backfill) are
> withdrawn** — the `inventory:branch_warehouse_backfill` task and `Inventory::BranchWarehouseBackfill` were removed
> before they were ever run. Steps 1–3 (classifying unclassified warehouses, `inventory:warehouse_classification_plan`)
> and Step 8 (open Stock Issues) still apply. A location's warehouse is now an optional **association**, rolled out
> with `docs/inventory/location_warehouse_rollout.md`. The text below is kept as the record of the 2026-12-02 plan.

**Every step that writes data needs the owner's explicit approval, given for that step and that business.**
Nothing in this runbook is run automatically by a deploy, a migration or a job. The read-only steps may be run
on a replica or an approved environment at any time.

## What this rolls out (decided 2026-12-02)

* Every branch, of every type (Sales, Laundry, HQ, Maintenance, Warehouse, Other, future), owns exactly one branch
  warehouse: `kind = branch`, its `branch_id`, named `<Branch Name> – المخزن`.
* New branches get it on creation, an active branch that has none gets it on its next update, an inactive branch
  gets it on reactivation (code: `OrganizationAccess::BranchProvisioning`, `Inventory::BranchWarehouseProvisioning`).
* **Existing** branches without one are handled here, in two steps: first every **unclassified** warehouse
  (`kind IS NULL`) is reviewed and classified — to the branch whose physical site it is, otherwise as central — and
  only then are the remaining branches backfilled with a new, empty warehouse. An existing site is never duplicated.
* **Inactive branches are not backfilled.** They get their warehouse when reactivated.
* Owning a warehouse grants nobody access. Roles reach warehouses only through their Selected Warehouses (or, for
  Sales branches only, the Branch Warehouse scope). Step 6 covers the role review.
* Nothing here moves stock, rewrites a movement or document, or turns old supply links into transfers.

## Preconditions

1. The provisioning change (every branch type) and the Finance non-Sales line are merged **and deployed**.
2. A fresh, verified backup of the production database exists (`pg_dump`, restored once into a scratch database to
   prove it is readable). Note its file name and time in the change record.
3. An **active** user of the business who manages branches (an owner is simplest) is chosen as the actor; every
   audit entry names them. Write down `ACTOR_ID` and `BUSINESS_ID`.
4. The read-only checks below were run and reviewed.
5. The owner approved the classification list (step 3) and, separately, the backfill list (step 5).

## Read-only checks (replica / approved environment only)

```sql
-- R1 Branches without a branch warehouse (type, active)
SELECT b.business_id, b.id, b.name, b.branch_type, b.active FROM branches b
WHERE NOT EXISTS (SELECT 1 FROM warehouses w WHERE w.branch_id = b.id) ORDER BY 1, 4, 3;

-- R2 Unclassified warehouses with their stock and history (classify these first)
SELECT w.business_id, w.id, w.name, w.status,
       COALESCE(SUM(CASE WHEN m.direction = 'in' THEN m.quantity ELSE -m.quantity END), 0) AS on_hand,
       COUNT(m.id) AS movements
FROM warehouses w LEFT JOIN inventory_movements m ON m.warehouse_id = w.id
WHERE w.kind IS NULL GROUP BY 1, 2, 3, 4 ORDER BY 1, 3;

-- R3 Name collisions with the generated names
SELECT b.id, b.name, w.id AS taken_by, w.kind, w.branch_id FROM branches b
JOIN warehouses w ON w.business_id = b.business_id AND LOWER(w.name) = LOWER(b.name || ' – المخزن')
WHERE w.branch_id IS DISTINCT FROM b.id;

-- R4 Inconsistent ownership (must be empty — the check constraint / unique index forbid it)
SELECT id, name, kind, branch_id FROM warehouses WHERE (kind = 'branch') <> (branch_id IS NOT NULL);
SELECT branch_id, COUNT(*) FROM warehouses WHERE branch_id IS NOT NULL GROUP BY 1 HAVING COUNT(*) > 1;
SELECT w.id FROM warehouses w JOIN branches b ON b.id = w.branch_id WHERE b.business_id <> w.business_id;

-- R5 Roles and their warehouse scopes (step 6)
SELECT r.id, r.name, s.permission, COUNT(*) AS warehouses
FROM permission_role_warehouse_scopes s JOIN permission_roles r ON r.id = s.permission_role_id GROUP BY 1, 2, 3 ORDER BY 1, 3;
SELECT id, name, permission_scopes FROM permission_roles WHERE permission_scopes::text LIKE '%branch_warehouse%';
```

## Step 1 — classification plan (read-only)

```
bin/rails inventory:warehouse_classification_plan ACTOR_ID=<id>
```

It lists every unclassified warehouse of the actor's business with its on-hand quantity, movement count, other
referencing records, and the active branches **without** a warehouse whose name it matches:

| Verdict | Meaning | What a person does |
|---|---|---|
| `SINGLE_CANDIDATE` | one branch's name matches | Confirm it is that branch's physical site. If yes, classify it to the branch; if not, classify as central. |
| `AMBIGUOUS` | several branches match | Decide manually from the physical facts. Never guess. |
| `NO_CANDIDATE` | no branch matches | Central, or the branch it physically belongs to (e.g. a warehouse named "Laundry Warehouse" that is the laundry's site), after manual review. |

It ends with `NOTHING WAS WRITTEN.`

## Step 2 — manual review (record the decisions)

For every warehouse from step 1, record in the change record: warehouse id and name, decision (`branch <id>` or
`central`), the reason, who confirmed the physical site. Rules:

* A warehouse holding stock or history keeps both whatever its classification — classification changes only
  `kind` / `branch_id`.
* **Classification is permanent** (`Warehouse#structural_identity_unchanged`): once classified, kind and branch can
  never change. If unsure, stop and ask.
* A branch can own only one warehouse. Classify an existing site **before** that branch is backfilled — afterwards it
  can no longer be classified to that branch.
* A Warehouse-type branch gets its own branch warehouse like every other branch. If an unclassified warehouse **is**
  that site, classify it to the branch instead.
* If identity is unclear, leave it unclassified and report it — the backfill then keeps refusing that business (step 4).

## Step 3 — classify (writes; owner approval required)

Only the warehouses approved in step 2, one at a time: **Inventory → Warehouses → (warehouse) → Classify**, choose
Central or Branch (any active branch type without a warehouse), enter the reason recorded in step 2, confirm.
Each classification is audited (`classify`, actor, old / new kind and branch, reason). Re-run step 1 afterwards — it
should list nothing.

## Step 4 — backfill plan (read-only)

```
bin/rails inventory:branch_warehouse_backfill ACTOR_ID=<id> APPROVED_BUSINESS_IDS=<business id>
```

Every branch of the actor's business gets a status: `READY` (a new empty warehouse would be created),
`ALREADY_PROVISIONED`, `NAME_COLLISION` (rename the colliding warehouse or the branch first), `INCONSISTENT_STATE`
(stop and investigate), `REQUIRES_MANUAL_REVIEW` — an inactive branch (skipped by design; provisioned on
reactivation), a business not approved, or **unclassified warehouses still present** (go back to step 1). It ends
with `DRY RUN — nothing was written.`

## Step 5 — backfill (writes; owner approval required)

Only the `READY` branches the owner approved, listed explicitly:

```
bin/rails inventory:branch_warehouse_backfill ACTOR_ID=<id> APPROVED_BUSINESS_IDS=<business id> BRANCH_IDS=<id,id,…> EXECUTE=1
```

* Writes only with `EXECUTE=1` exactly; refuses an inactive actor, a business not approved, an open transaction.
* One transaction per branch, re-checked under the business → branch locks: a branch that is no longer `READY` is
  reported `FAILED` with the reason and nothing is written for it; the others continue.
* Idempotent: re-running lists the done branches as `ALREADY_PROVISIONED`, never a second warehouse.
* Each new warehouse is empty and audited (`create`, source `branch_backfill`, the actor).
* The task exits non-zero if any branch failed — every branch is still reported.

## Step 6 — access review (writes through the role screen; owner decision)

New branch warehouses are reachable by **nobody but owners** until added to a role's Selected Warehouses
(Roles → Edit → the permission's warehouse scope). Use R5 to list roles; for each role that should operate a new
warehouse (accountants reviewing everything, laundry operators with `record_batch_consumption`, HQ / maintenance
staff), add it explicitly. The Branch Warehouse scope stays Sales-only — non-Sales staff always use Selected
Warehouses. Every change is audited by the role screen.

## Step 7 — laundry and other stock moves (normal operations)

Laundry batches consume materials only from the laundry branch's own warehouse. Stock held centrally reaches it by an
ordinary **Stock Transfer** (central → laundry warehouse), approved / dispatched / received as usual — never by an
opening balance, an adjustment or a Stock Issue.

## Step 8 — open Stock Issues: the beneficiary rule (normal operations, no data change)

Since the Stock Issue attribution rules (decided 2026-12-02), a **draft** or **pending** issue from a central or
unclassified warehouse must name its beneficiary branch — or Unallocated with a reason — before it can be submitted
or approved. Its page shows a banner with a link to choose it; editing a pending issue returns it to draft (it
reserved nothing). Without a choice, a pending issue can still be rejected and a draft deleted or cancelled, as before. **Approved** and issued issues stay exactly as
recorded (legacy) and are confirmed without one. A branch warehouse's issue is always its owner's: nothing to do.
Nothing is backfilled: the choice is made by the people handling each issue, in the app, and audited.

```sql
-- S1 Open central issues that still need a beneficiary (expect these to block at submit / approve)
SELECT si.business_id, si.id, si.issue_number, si.status, w.name AS warehouse, si.created_at
FROM stock_issues si JOIN warehouses w ON w.id = si.warehouse_id
WHERE si.status IN ('draft', 'pending_approval') AND si.cost_attribution IS NULL
  AND w.kind IS DISTINCT FROM 'branch'
ORDER BY 1, 4, 6;

-- S2 Approved issues kept as legacy (no action; confirmed as recorded)
SELECT si.business_id, COUNT(*) FROM stock_issues si
WHERE si.status = 'approved' AND si.cost_attribution IS NULL GROUP BY 1;
```

Share S1 with each business's issue approvers before the release reaches them, so open work is not a surprise.

## Verification (read-only)

```sql
-- V1 Every ACTIVE branch has exactly one branch warehouse (expect no rows)
SELECT b.id, b.name FROM branches b
WHERE b.active AND (SELECT COUNT(*) FROM warehouses w WHERE w.branch_id = b.id AND w.kind = 'branch') <> 1;

-- V2 No unclassified warehouse remains (expect no rows, or only the ones deliberately left for review)
SELECT id, name FROM warehouses WHERE kind IS NULL;

-- V3 What this rollout wrote, from the audit trail
SELECT action, metadata->>'source' AS source, COUNT(*) FROM audit_logs
WHERE auditable_type = 'Warehouse' AND created_at >= '<rollout start>' GROUP BY 1, 2;

-- V4 Stock is unchanged: compare SUM(signed quantity) per product with the pre-rollout snapshot
SELECT product_id, SUM(CASE WHEN direction = 'in' THEN quantity ELSE -quantity END) FROM inventory_movements GROUP BY 1;
```

## Compensation / rollback

* **A backfilled warehouse created by mistake** (still empty, nothing references it): delete it from the Warehouses
  page (reason required, audited — `WarehouseManager#destroy` refuses one that holds anything). The branch then gets a
  new one on its next update or reactivation.
* **A wrong classification** cannot be undone (kind and branch are permanent). Compensate operationally: move the
  stock with Stock Transfers to the right warehouse, and record the decision. Never edit `kind` / `branch_id` in SQL.
* **Reverting the code** leaves the created warehouses in place, which is harmless.
* **Restoring the backup** loses every change made since it was taken — only with the owner's explicit approval.
* History is never deleted or rewritten: no movement, document, audit entry or retained supply-link row is removed.
