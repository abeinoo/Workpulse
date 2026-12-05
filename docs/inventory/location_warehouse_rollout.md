# Location ↔ Warehouse association — rollout runbook

Design: `docs/architecture/location-warehouse-association.md`.

**Every step that writes data needs the owner's explicit approval, for that step and that business.** Nothing here runs
automatically: no deploy, migration or job associates a warehouse. The read-only steps may be run on a replica or an
approved environment at any time.

## What is rolled out

| Part | Effect |
|---|---|
| Schema | Migration `20261203100000` adds `warehouses.associated_branch_id` (nullable). Every existing warehouse starts **unassociated**. No row is written. |
| Locations | Creating, updating or reactivating a location never creates a warehouse. Deleting one never deletes a warehouse. |
| Laundry | Consumption works only from the warehouse **associated** with the Laundry location. Without one it is blocked with an instruction. |
| Ownership, attribution, access, reports | Unchanged. The legacy `kind = 'branch'` + `branch_id` ownership keeps driving Stock Issue owner attribution, the Sales-only `branch_warehouse` scope and Branch Comparison. |

Consequence to plan for: after deploy, a Laundry location consumes nothing until a warehouse is associated with it (step 4).

## Preconditions

1. PRs B–G are merged **and deployed**, and migration `20261203100000` has been applied by the deploy.
2. A fresh, verified production backup exists (`pg_dump`, restored once into a scratch database). Record its file name and time.
3. An **active** user who manages locations (`manage_branches`; an owner is simplest) is the actor. Every audit entry names them. Record `ACTOR_ID` and `BUSINESS_ID`.
   - **`ACTOR_ID` must be the person who approved this rollout.**
   - The task verifies that user's authority (active, `manage_branches`, business approved) and records their name.
   - It **cannot** verify who is operating the shell, so the operator must not use anyone else's id.
4. The read-only checks below have been run and reviewed.

## Read-only checks (replica / approved environment)

Run in `psql` inside `BEGIN READ ONLY; … ROLLBACK;`.

```sql
-- R1 locations
SELECT business_id, id, name, branch_type, active FROM branches ORDER BY 1, 2;
-- R2 warehouses: kind, owner, association, stock, history, retired supply links
SELECT w.business_id, w.id, w.name, coalesce(w.kind, '(unclassified)') AS kind, w.branch_id AS owner, w.associated_branch_id AS associated, w.status,
       (SELECT count(*) FROM inventory_movements m WHERE m.warehouse_id = w.id) AS movements,
       (SELECT coalesce(sum(CASE WHEN direction = 'in' THEN quantity ELSE -quantity END), 0) FROM inventory_movements m WHERE m.warehouse_id = w.id) AS on_hand,
       (SELECT string_agg(DISTINCT s.branch_id::text, ',') FROM warehouse_branch_supplies s WHERE s.warehouse_id = w.id) AS retired_links
FROM warehouses w ORDER BY 1, 2;
-- R3 locations owning more than one warehouse (must be empty: unique index)
SELECT branch_id, count(*) FROM warehouses WHERE branch_id IS NOT NULL GROUP BY 1 HAVING count(*) > 1;
-- R4 Laundry locations and whether they have consumed before
SELECT b.business_id, b.id, b.name, count(c.id) AS consumptions
FROM branches b LEFT JOIN laundry_batches lb ON lb.laundry_branch_id = b.id
LEFT JOIN laundry_batch_consumptions c ON c.laundry_batch_id = lb.id
WHERE b.branch_type = 'laundry' GROUP BY 1, 2, 3;
```

## Step 1 — plan (read-only)

```
bin/rails inventory:location_warehouses:plan ACTOR_ID=<id>
```

The task lists every location of the actor's business with one status:

| Status | Meaning |
|---|---|
| `PROPOSED` | The location **owns** exactly one active warehouse that nothing is associated with. The proposal is to associate it with its owner, the relationship already in force. |
| `ALREADY_ASSOCIATED` | Nothing to do. |
| `NO_WAREHOUSE` | Valid as it is. A location may have no warehouse. |
| `REQUIRES_MANUAL_REVIEW` | One of: a Laundry location without a warehouse, an inactive location or owned warehouse, retired supply links naming candidate warehouses (shown as hints, never proposed), or more than one owned warehouse. |

It then lists every warehouse that no location owns or is associated with: central and unclassified, with stock and history. Nothing is proposed by name. The output ends with `NOTHING WAS WRITTEN.`

## Step 2 — manual review (record the decisions)

For each `REQUIRES_MANUAL_REVIEW` line, decide with the owner and record the decision:
- link a specific existing warehouse: an explicit pair listed in both `PAIRS` and `MANUAL_PAIRS` (step 4);
- leave the location without one;
- for an inactive owned warehouse, reactivate it first or leave it.

**Laundry locations need a decision before Laundry consumption is used again.** Do not create a warehouse as part of this
rollout. If one is genuinely needed, create it from the location itself: **Locations → (location) → Edit → Warehouse → Create a new warehouse** (warehouses are created only from a location since 2026-12-03). This is possible only for a location that has no warehouse and owns no unlinked legacy warehouse: a location's warehouse is set once and can never be removed or replaced.

## Step 3 — owner approval

The owner approves:
- that the `PROPOSED` lines of step 1 are correct;
- the exact pair list for step 4, with any `MANUAL_PAIRS`.

## Step 4 — link from explicit pairs (writes; approval required)

Every link is a typed `location_id:warehouse_id` pair that the owner has approved for that environment (decision Q3). Nothing is inferred from names or from ownership. The plan from step 1 is only a cross-check.

```
bin/rails inventory:location_warehouses:apply ACTOR_ID=<id> APPROVED_BUSINESS_IDS=<business id> PAIRS=<loc:wh,loc:wh,…>            # dry run
bin/rails inventory:location_warehouses:apply ACTOR_ID=<id> APPROVED_BUSINESS_IDS=<business id> PAIRS=<loc:wh,loc:wh,…> EXECUTE=1
```

- **Development's approved pairs:** `PAIRS=3:2,4:3,5:4` (step 1 output of 2026-12-03). **Production's pairs must come from Production's own step 1 output.**
- **A pair that is not the plan's own `PROPOSED` pair** is refused unless it is also listed in `MANUAL_PAIRS` (separately approved).
- **Never accepted, `MANUAL_PAIRS` or not:**
  - a Location or warehouse of another business, or one that is missing;
  - the transit warehouse;
  - an inactive warehouse;
  - a warehouse owned by another Location;
  - a warehouse already linked elsewhere;
  - a Location already linked.

  An existing link is never overwritten.
- **The input is refused before anything is read or written** when:
  - PAIRS is missing or malformed;
  - a Location or a warehouse is named twice;
  - `MANUAL_PAIRS` lists pairs that are not in `PAIRS`;
  - the business is not in `APPROVED_BUSINESS_IDS`.

  The retired `LOCATION_IDS` input is refused too.
- **Writes only with `EXECUTE=1` exactly. The whole batch is one transaction — every pair is linked, or none.**
  - Locks: the business row, then every named Location (ascending id), then every named warehouse and every warehouse already linked to those Locations (ascending id).
  - Under the locks, the actor is re-authorized and every pair is re-checked.
  - **Any refusal, failed link, failed audit write, lost permission or unexpected error rolls the entire batch back.** The task prints `ROLLED BACK` (or `UNEXPECTED ERROR`, which is also reported) and exits non-zero.
    - **One exception:** if an unexpected error happens while committing (for example a lost connection), the outcome is unknown. Run the same command without `EXECUTE=1` to see the actual state.
  - It refuses to run inside a transaction opened by the caller.
- **Audit:** each link is audited fail-closed: `associate_location`, the actor, the Location, source `rollout_pairs`.
- **Only `warehouses.associated_branch_id` is written.** Kind, ownership, status, stock, movements and documents are untouched.
- **Idempotent:** a pair already linked is reported `ALREADY_ASSOCIATED` and writes nothing. After a rollback, the same command can simply be run again.
- **The task exits non-zero** if any pair is refused or fails.
- **Never run by a migration, a deploy or a job.**

## Verification (read-only)

1. Re-run step 1, and the step 4 dry run with the same `PAIRS`. Every approved pair should be `ALREADY_ASSOCIATED`.
2. R2 shows each `associated` value exactly as approved. No warehouse kind, owner, status, stock or movement changed (compare with the pre-rollout R2 output).
3. `SELECT action, count(*) FROM audit_logs WHERE auditable_type = 'Warehouse' AND action IN ('associate_location','dissociate_location') AND created_at > '<start>' GROUP BY 1;` matches the number of associations made.
4. On a Laundry batch page of an associated Laundry location, the consumption form shows that warehouse. Without an association, it shows the blocking instruction.
5. Access is unchanged: R5 of `branch_warehouse_rollout.md` (role scopes) gives the same rows as before.

## Compensation / rollback

- **A wrong association:** no application path can undo it. A location's warehouse is set once (decision R-e); the Location page and the association service have no unlink, move or replace. Correcting it needs a **separately approved, audited data fix**. That is why each environment's exact pair list is approved before `EXECUTE=1`.
- **Code rollback:** reverting the code leaves the links in place. They are data, recorded by their `associate_location` audit entries. Migration `20261203100000` can only be rolled back once the column is empty (`SELECT count(*) FROM warehouses WHERE associated_branch_id IS NOT NULL` must be 0), which would itself be an approved data change. In practice, roll forward.
- The backup from precondition 2 is for disasters only. Restoring it discards every change made since.

## Development snapshot (2026-12-03)

The Development database is a production restore, at migration `20261202110000`. It was read in a read-only transaction and rolled back.

| Business | Location (id, type) | Owns | Proposed | Notes |
|---|---|---|---|---|
| 1 | Riyadh HQ (1, sales) | — | — | `NO_WAREHOUSE`. The business has no warehouses. |
| 1 | Jeddah Branch (2, sales) | — | — | `NO_WAREHOUSE` |
| 2 | صالون جدو - شارع شبرا (3, sales) | #2 «… – المخزن», on hand 366, 131 movements | #2 | `PROPOSED` |
| 2 | صالون جدو - الترعة البولاقية (4, sales) | #3, on hand 2, 2 movements | #3 | `PROPOSED`. The retired supply link (#3 → 4) agrees. |
| 2 | صالون جدو - مدينة نصر (5, sales) | #4, on hand 151, 105 movements | #4 | `PROPOSED` |
| 2 | دراي كلين (6, laundry) | — | — | `REQUIRES_MANUAL_REVIEW`: a Laundry location without a warehouse. It has no laundry batches, so nothing is blocked that works today. |

Business 2 also has:
- central #1 «المخزن الرئيسي» (on hand 2244, 2455 movements), listed for manual review and never proposed;
- the transit warehouse #5, which is never associated.

There are no unclassified warehouses and no location with more than one candidate. **The production state must be re-read with R1–R4 before step 1.** This snapshot may be stale.
