# Warehouse ↔ Location: one canonical link (D1–D5)

Status:
- **Decisions D1 … D5 (including D3b and D3c) were approved by Ahmed on 2026-12-03.**
- **No implementation phase is authorized.** Every phase below needs its own explicit approval before work starts, and again before any data-changing or behavior-changing step runs.

Related documents:
- `docs/architecture/location-warehouse-association.md` (the association)
- `docs/architecture/warehouse-retirement.md` (lifecycle and retirement, R-a … R-e, Q1 … Q4)
- `docs/inventory/location_warehouse_rollout.md` (rollout runbook)

## 1. Terms

| Term | Meaning |
|---|---|
| **Association** (canonical after P1) | `warehouses.associated_branch_id`: the Location the warehouse belongs to. Set once, never changed (R-e). |
| **Legacy ownership** | `kind = 'branch'` + `warehouses.branch_id`. It is kept for historical compatibility only. After P1 it always equals the association (DB check), and it is never written again after P6. |
| **Sales Location** | a `branches` row with `branch_type = 'sales'` |
| **In service** | `status <> 'retired'` (`active` or `inactive`) |
| **Stored attribution** | `stock_issues.branch_id` / `cost_attribution` / `unallocated_reason`, and `inventory_movements.branch_id` copied at posting. History is read from these, never re-derived. |

**Central warehouse #1** «المخزن الرئيسي» on Development is the reference edge case. It has `kind = 'central'` and is associated with Location 7 «المخزن» (type `warehouse`). It is a **central** warehouse in every rule below:
- it never gets automatic attribution;
- it is never "a Sales Location's own warehouse";
- it is never renamed by a Location rename.

## 2. Approved decisions (exact conditions)

### D1 — Canonical relationship
- After the parity prerequisite (P0 + P1), `associated_branch_id` is the **only** link that new logic reads.
- `branch_id` and `kind` are kept as they are, and are never rewritten or reclassified.
- Historical issues, movements, costs and audit records are never rewritten.
- **No live reader is switched before:**
  - the explicit-pair association rollout has run in that environment (P0), and
  - the parity protection is validated there (P1).
- **Mechanism:** every reader that resolves a warehouse's Location through the association is gated by one per-environment switch, `INVENTORY_LOCATION_ASSOCIATION_READS=1` (`Rails.configuration.x.inventory.location_association_reads`).
  - The switch is **off by default**; while it's off, the existing ownership-based readers stay in force.
  - Turning it on in an environment is a deploy-time change that needs its own approval, after P0 has run and P1 has validated there.
  - First user: the Warehouses index Location column (#189, merged with #188 on 2026-12-05 as `d8e22684`; switch **off**, not deployed). Later: P2–P4.

### D2 — `branch_warehouse` access scope
- It is kept.
- It resolves to the **in-service associated warehouse** of the user's **current shift Location** on the current business day (`User#effective_branch_on(BusinessDay.current)`).
- It requires all of the following, unchanged from today:
  - the Location is an **active Sales Location** of the user's business;
  - only the business owner can grant the scope;
  - the explicit inventory permission is configured with that scope on the user's role.
- Association alone never grants access. Retired warehouses and the transit warehouse are never resolved.
- It is **not** replaced by Selected Warehouses: roles are shared across Locations, so a fixed list would widen access.

### D3 — Stock Issue attribution
- **Automatic attribution only** when the source warehouse is associated with an **active Sales Location**. The issue is then attributed to that Location, with no other choice.
- **Every other source requires an explicit beneficiary** (an active Location of the business) or **Unallocated** with a reason. This covers central warehouses (including #1 / Location 7), Laundry, `warehouse`-type, HQ, and any other non-Sales Location.

### D3b — New attribution value
- `location_warehouse` is added for the new association-based automatic attribution.
- Existing `warehouse_owner` values and every historical record are kept.
- **Existing non-issued drafts recorded as `warehouse_owner`:**
  - they stay valid if their warehouse is still owned by, and associated with, that same Location;
  - they are never silently converted.
- `warehouse_owner` is **not written for new issues** after P3.

### D3c — Inactive Sales Location
- If the associated Sales Location is **inactive**, nothing is forced. The user must choose a beneficiary (active Locations only) or Unallocated with a reason.

### D4 — Reports
- The current warehouse-to-Location mapping uses `associated_branch_id`.
- **Branch Comparison includes only Sales Locations' own warehouses.** Warehouse #1 stays a central row even though it is associated with Location 7.
- Consumption, finance and profitability keep using stored attribution (`ConsumptionLedger::BRANCH_SQL`).
- A **retired** warehouse keeps its association, so it stays mapped to its Location for the periods it was active.

### D5 — Warehouse names on a Location rename (option c)
- On a Location rename, an associated **in-service** warehouse is renamed **only if** its current name is **exactly** the generated default for the **old** Location name: `"#{old_name} – المخزن"` (`WarehouseManager.branch_warehouse_name`).
- A custom name is never overwritten. Neither is a de-duplicated `… (2)` name (O3, approved).
- **If the new default name is already used** by any warehouse of the business (case-insensitive, retired included):
  - the warehouse rename is **skipped**;
  - a `warehouse_rename_skipped` audit entry records the reason;
  - **the Location rename still succeeds.**
- **Retired warehouses are never renamed.**
- Being associated is not enough to trigger a rename: #1 «المخزن الرئيسي» never matches «المخزن – المخزن», so it is never renamed.
- **The rename can never block the Location rename:**
  - it runs in its own savepoint after the Location is saved;
  - any refusal, collision or audit failure rolls back only the warehouse rename;
  - an audit failure is also reported through `Audit::SafeReporting`.
- This replaces today's ownership-based `rename_branch_warehouse`, which always renames and **blocks** the Location update on a collision.

## 3. Phased plan

Every phase:
- is one isolated PR;
- **needs Ahmed's explicit approval to start, and again before any step that changes data or behavior in an environment**;
- is merged and deployed only with approval.

**Order:**
- P0 → P1 come first.
- P2, P3 and P4 each depend on P1 and are otherwise independent; the recommended order is P2 → P3 → P4.
- P5 depends on P1.
- P6 comes last.

The retirement series (R1–R6, `warehouse-retirement.md`) needs #187 merged and P0 done. R6 (M2) needs P1.

### P0 — Explicit-pair association rollout (Q3)

| | |
|---|---|
| **Change** (PR #191) | `inventory:location_warehouses:apply` takes `PAIRS=<location>:<warehouse>,…`.<br>• Rules per pair: same business; the Location has no warehouse; the warehouse is unlinked, in service, not transit; an owned warehouse only with its owner.<br>• A pair that differs from the read-only plan is refused unless listed in `MANUAL_PAIRS`.<br>• Writes only with `EXECUTE=1` and `APPROVED_BUSINESS_IDS`; names are never used.<br>• **The whole batch is one transaction:** business → Locations → warehouses locked; the actor re-authorized; every pair re-checked under the locks. Any refusal, failed link, failed audit, lost permission or error rolls back every pair.<br>• Idempotent (already-linked pairs report `ALREADY_ASSOCIATED`).<br>• Each link is audited `associate_location` (source `rollout_pairs`). |
| **Read-only verification first (each environment)** | Runbook R1–R4, the `plan` task output, and Q-P0 below. Ahmed approves the exact pair list for that environment. Development's verified plan is `3:2, 4:3, 5:4`. **Production must be read separately** (no access from here). |
| **Approval boundaries** | ① merging the task code; ② running it on Development with the approved pairs (dry run, then `EXECUTE=1`); ③ deploying #180–#185 + this task to Production; ④ running it on Production with Production's approved pairs |
| **Rollback / forward recovery** | It only fills `associated_branch_id`. **No application path can undo a link** (R-e: #187, merged 2026-12-05, removed unlinking; R1 will add the database guard). An environment still running a build from before #187 has the old unlink path until #187 is deployed there. A wrong pair can only be corrected by a separately approved, audited data fix. That's why each environment's exact pair list is approved before `EXECUTE=1`. |
| **Tests** | pairs parsing; each refusal; plan mismatch without `MANUAL_PAIRS`; dry run writes nothing; `EXECUTE=1` writes exactly the pairs; ownership columns unchanged; audit per pair |

**Q-P0 parity read (read-only, `BEGIN READ ONLY … ROLLBACK`), each environment:**
```sql
-- must be 0 before P1 can be validated:
SELECT count(*) FROM warehouses
 WHERE kind = 'branch' AND associated_branch_id IS DISTINCT FROM branch_id;
-- must be empty: a Location holding an in-service warehouse other than its owned one
SELECT w.branch_id, o.id FROM warehouses w JOIN warehouses o
  ON o.associated_branch_id = w.branch_id AND o.id <> w.id AND o.status <> 'retired'
 WHERE w.kind = 'branch';
```
Plus a list of any non-transit warehouse with no Location (M2 cleanup input, not part of P1).

### P1 — Parity protection

| | |
|---|---|
| **Change** | Check `warehouses_owned_equals_associated`: `kind IS DISTINCT FROM 'branch' OR associated_branch_id = branch_id`, added `NOT VALID`. |
| **Precondition** | Q-P0 parity read = 0 in that environment, reviewed by Ahmed. |
| **Approval boundaries** | ① adding the `NOT VALID` constraint (deploy); ② `VALIDATE CONSTRAINT` per environment, only after the parity read = 0 there |
| **Rollback** | Drop the constraint. No data involved. |
| **Tests** | positive and negative; existing violating fixture refused only on `VALIDATE` |

### P2 — D4 reports

| | |
|---|---|
| **Change** | Replace ownership reads with association reads (current view: in service; history: any status). "Own warehouse" = associated with a **Sales** Location. |
| **Code paths** | `Inventory::ReportBranches` (`owned_warehouse_ids`, `owner_branch_ids`) · `Inventory::ReportsController#low_stock_warehouse_ids` · `Inventory::Reports::BranchComparison` (`own_warehouses`, the `owner:` column, the outflow rule `warehouse.kind_branch?`) and `BranchComparisonExport` (owner labels) · `Inventory::Reports::AvailabilityReconciliation` (`kind: "branch"`) · `Inventory::ProductAvailabilityOverview` (`branch_pairs` / `central_pairs`, sort) · `Warehouse#availability_included_by_default?` (see O1) |
| **#1 edge** | #1 is never "own": Location 7 is not Sales. It stays a central row with its central outflow rule. |
| **Approval boundary** | behavior change on deploy (expected identical for existing data) |
| **Rollback** | revert the code (no data) |
| **Tests** | before/after characterization (extend `spec/services/inventory/location_association_reports_compat_spec.rb`) on a parity fixture mirroring Development (#1–#6, Locations 3–7): every report identical; a new Sales Location's warehouse covered; a retired warehouse still mapped in past periods; #1 still central; finance profitability unchanged |

### P3 — D3 / D3b / D3c attribution

| | |
|---|---|
| **Database** | `stock_issues_cost_attribution_known` and `stock_issues_cost_attribution_branch` accept `location_warehouse` (branch required). **Rewrite `stock_issue_attribution_matches_source()`:**<br>• `location_warehouse` ⇒ `branch_id` = the source warehouse's `associated_branch_id`, which must be an active Sales Location; the warehouse is in service.<br>• `warehouse_owner` ⇒ unchanged rule (owned and owner), so historical and open rows stay valid.<br>• A source associated with an active Sales Location must use `location_warehouse` (or `warehouse_owner` for a pre-existing open draft whose owner equals the Location).<br>• Every other source must use `beneficiary` / `unallocated`.<br>`stock_issue_attribution_frozen` is unchanged: an issued issue's attribution never changes. |
| **Application** | `StockIssue::COST_ATTRIBUTIONS`; `Inventory::IssueAttribution` (`resolve`, `recheck`, `owner`, the legacy branch); every caller (draft, editor, importer, Quick Issue, approval/confirmation recheck). |
| **Consumers of `cost_attribution` that must understand `location_warehouse`** | `app/models/stock_issue.rb` (`COST_ATTRIBUTIONS`, `cost_attribution_shape`, `legacy_attribution?`) · `app/services/inventory/issue_attribution.rb` · `app/services/inventory/stock_issue_editor.rb` (audit before/after) · `app/controllers/inventory/stock_issues_controller.rb` (attribution history, lines ~425–435: `when "beneficiary", "warehouse_owner"`) · `app/helpers/inventory_helper.rb` (`beneficiary_selection`, `issue_beneficiary_label`, `issue_attribution_label`) · `app/views/inventory/stock_issues/show.html.erb` (legacy and badge conditions, `kind_branch?` check) · `_form`, `_warehouse_field`, `import`, `import_preview`, `quick_issues/_dialog` (the owner hint becomes the Location hint) · `app/javascript/controllers/issue_beneficiary_controller.js` (locked "owner" display) · locales `inventory.stock_issues.beneficiary.attributions.*` and `attribution.errors.*` (EN + AR) · DB checks and triggers above · reports: none read the value (they use stored `branch_id`), confirmed by grep. |
| **#1 edge** | Issues from #1 always need an explicit beneficiary or Unallocated. |
| **D3c** | Owned warehouse #2–#4 whose Sales Location becomes inactive: explicit choice (today the owner is forced even if inactive). |
| **Approval boundaries** | ① migration (constraint and trigger) on deploy; ② behavior change: new issues from Sales Locations get `location_warehouse` |
| **Rollback / forward recovery** | Once any `location_warehouse` row exists, **never remove the value** from the checks. Reverting the code only stops new ones; the trigger and checks stay permissive. No historical row is rewritten. |
| **Tests** | matrix by source: owned+associated active Sales; associated-only active Sales; inactive Sales (D3c); central #1 (Location 7); Laundry #6; HQ/other; retired (refused); transit (refused). Every path (draft, editor, importer, Quick Issue, approval recheck); pre-existing `warehouse_owner` draft still approvable; issued issues frozen; trigger positive and negative; EN/AR labels; ConsumptionLedger and finance totals unchanged |

### P4 — D2 access scope

| | |
|---|---|
| **Change** | `Inventory::WarehouseAccess.scoped_warehouse_ids_for`, `branch_warehouse` branch: `own.in_service.where(associated_branch_id: branch.id)`, with active Sales, same business and shift checks unchanged. Update the role-editor help text (EN/AR). |
| **Unchanged** | `User#inventory_warehouse_ids`, owner-only granting (`Inventory::RoleWarehouseScopes.replace!`, `:branch_warehouse_owner_only`), `WAREHOUSE_SCOPE_OPTIONS`, Selected Warehouses |
| **Verification before the behavior change** | A read-only per-user comparison, before vs after the resolver (script or spec against a Development snapshot): every active user's warehouse ids for every permission must be identical. Development currently has role 4 «مدير فرع» (2 users) and role 7 «استقبال» (11 users) on `branch_warehouse`. |
| **Approval boundaries** | ① security review; ② deploy (behavior change; expected identical for existing data) |
| **Rollback** | revert the code (no data) |
| **Tests** | identical access before/after for all fixture users; non-Sales (Laundry 6, warehouse-type 7 → #1 never reached), inactive Location, other business, no shift, retired, transit → `[]`; association without the permission grants nothing |

### P5 — D5 rename (option c)

| | |
|---|---|
| **Change** | Replace `OrganizationAccess::BranchProvisioning#rename!` / `WarehouseManager#rename_branch_warehouse` with a `LocationWarehouse` contract operation `location_renamed!(branch:, old_name:, actor:)`, called by `UpdateBranch` after save, in its own savepoint. Rules in §2 D5. Audits: `rename` (source `location_rename`, old and new names) or `warehouse_rename_skipped` (reason `name_taken` / `audit_failed` / `not_default`, the latter only if useful). Lock order: business → Location → warehouse, then the name advisory lock. Retire the `BranchProvisioning` contract, its initializer and the boundary-spec pins. |
| **Never blocks** | The contract operation never raises to `UpdateBranch`. A failure rolls back the inner savepoint only. |
| **Approval boundary** | behavior change on deploy (owned warehouses with custom names stop being renamed; collisions stop blocking) |
| **Rollback** | revert the code; renames already made stay, are audited, and can be undone on the Warehouse edit page |
| **Tests** | default name follows; custom name untouched; `(2)` name untouched (O3); collision with an active and with a retired warehouse → skipped + audited, Location renamed; audit failure → warehouse unchanged, Location renamed, error reported; retired never renamed; #1 never renamed; concurrency (two renames, rename vs new warehouse with the target name) |

### P6 — Remove the ownership write path and owner UI

| | |
|---|---|
| **Change** | `WarehouseManager#classify` no longer offers `branch` (central only, for any remaining unclassified warehouse); `classifiable_branches` removed. Owner labels become Location labels (`warehouse_branch_label`, `RoleWarehouseScopes.options_for` context, Stock Issue hints, `ProductsController` destination suggestion). `LocationWarehouseAssociation.blocker_for` reads the association only. |
| **Approval boundary** | behavior change on deploy |
| **Rollback** | revert the code |
| **Tests** | classification refuses `branch`; labels; no remaining reader of `owning_branch` / `kind_branch?` outside the frozen-history allowlist (architecture spec) |

## 4. Database objects affected

| Object | Phase | Change |
|---|---|---|
| check `warehouses_owned_equals_associated` | P1 | new (`NOT VALID` → `VALIDATE`) |
| check `warehouses_owned_associated_only_with_owner` | P1 | becomes redundant (kept) |
| checks `stock_issues_cost_attribution_known` / `_branch` | P3 | accept `location_warehouse` |
| function `stock_issue_attribution_matches_source()` | P3 | rewritten (§P3) |
| trigger `stock_issues_attribution_frozen` | — | unchanged |
| `warehouses.kind`, `warehouses.branch_id`, index `index_warehouses_one_per_branch`, `warehouses_branch_only_for_branch_kind` | — | unchanged (history) |
| retirement objects (M1, M2) | R1, R6 | per `warehouse-retirement.md` |

## 5. Test suites to run per phase

`spec/architecture` (dependency gate, boundary specs, new allowlists) · `spec/services/inventory` (attribution, access, reports, association, manager, retirement) · `spec/services/organization_access` (UpdateBranch / lifecycle, contract) · `spec/requests/inventory` (stock issues, quick issue, imports, reports, warehouses) · `spec/requests/admin` (Location form) · `spec/requests/security` · `spec/policies` · `spec/models` (stock_issue, warehouse, constraint and trigger specs) · `spec/services/finance` (profitability unchanged) · `spec/services/laundry` · `spec/i18n` · system specs for the stock issue forms and the Location page (EN + AR RTL) · two-connection concurrency specs for P0, P3 and P5.

## 6. Resolved questions O1–O3 (approved by Ahmed with D1–D5) and the open O4

O1–O3 were approved as proposed. Each is implemented in the phase named, which still needs its own approval; none is implemented yet.

- **O1 — Availability default inclusion (P2).** Today `Warehouse#availability_included_by_default?` includes **every active `kind = 'central'`** warehouse, so a warehouse created from a Laundry Location (#187 creates `central` warehouses) is included by default.
  - **Approved:** included by default = warehouses associated with an **active Sales Location**, and central warehouses. Warehouses of **non-Sales Locations** (for example Laundry) are **excluded** by default.
- **O2 — Report filter lists (P2).** **Approved:** Location 7 does **not** appear in report Location filters merely because central warehouse #1 is associated with it. It appears only when consumption is actually attributed to it.
- **O3 — De-duplicated default names (P5).** **Approved:** auto-rename applies only when the current name **exactly** matches the old default name. Names with a suffix such as `(2)` are never auto-renamed.
- **O4 — Production (open).** Every read-only check (runbook R1–R4, Q-P0) must be run by someone with Production access. No step on Production is planned without that output.
