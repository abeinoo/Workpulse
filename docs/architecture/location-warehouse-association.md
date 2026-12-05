# Locations (مقرات) and the optional Location ↔ Warehouse association

Status: **approved design** (owner decisions 2026-12-03), delivered in PRs A–G, then made **immutable** (decision R-e) by #187 (see §7, §9).
Supersedes the "every branch type owns exactly one warehouse" provisioning rule of PR #168 (2026-12-02).

The association becomes the canonical warehouse → Location link only after P0 and P1 (decisions D1–D5,
`docs/architecture/warehouse-location-canonical-link.md`). Retirement, the lifecycle rules R-a … R-e and Q1 … Q4 are in
`docs/architecture/warehouse-retirement.md`. Neither P1 nor retirement is implemented yet.

## 1. The model in one paragraph

A **Location** (UI: "Location" / «مقر»; internally still the `Branch` model and the `branches` table) is an
operational site of a business with an existing type (`Branch#branch_type`: sales, laundry, warehouse, HQ,
maintenance, other, …). A Location may be **associated** with zero or one Warehouse, and a Warehouse with zero or
one Location. Association is **not ownership** and **grants no access**. Once set, the association is **never
cleared, moved or replaced** (R-e). Creating a Location never creates a Warehouse unless the form asks for a new one.
Changing its type never creates, deletes or re-associates one.

## 2. Five concepts that must not be merged

| Concept | Where it lives | What it means | Who writes it |
|---|---|---|---|
| **Location** | `branches` (+ `branch_type`) | The site itself: type, address, manager, POS terminals, geofence, active flag. | `OrganizationAccess::CreateBranch` / `UpdateBranch` / `DeactivateBranch` / `ReactivateBranch` / `DeleteBranch` |
| **Warehouse ownership** (legacy) | `warehouses.kind = 'branch'` + `warehouses.branch_id` | The warehouse **is** the branch's own stock point. This drives Stock Issue owner attribution, the Sales-only `branch_warehouse` access scope, Branch Comparison's own warehouse and the report branch filter. It never changes once set (`Warehouse#structural_identity_unchanged`). | Classification only (`WarehouseManager#classify`, audited). Provisioning is retired by PR D. |
| **Location ↔ Warehouse association** (new) | `warehouses.associated_branch_id` | The Location a warehouse belongs to. Optional for legacy rows until P0; **set once, never changed** (R-e). Drives **Laundry consumption** (PR E), the Location page display and, once the D1 switch is on, the Warehouses index Location column. Nothing else today. | `Inventory::LocationWarehouseAssociation` only: `#create_for` (a new warehouse, inserted already associated) and `#call` (the one-time legacy link, used only by the P0 rollout) |
| **Stock Issue beneficiary / cost attribution** | `stock_issues.branch_id` + `cost_attribution`, copied to `inventory_movements.branch_id` | Which location's cost an issue is. Frozen once issued. | `Inventory::IssueAttribution` (unchanged) |
| **Warehouse authorization** | `permission_roles.permission_scopes` + `permission_role_warehouse_scopes` | Who may see or act on which warehouse, per inventory permission. `branch_warehouse` = the **owned** warehouse of the user's shift location, Sales only. | Role editor (unchanged) |

Other `branch_id` meanings are untouched by this redesign:
- **Work location / membership:** `shift_assignments`, `attendance_records`, `biometric_*`, `payroll_*`.
- **Finance location dimension:** `expenses`, `expense_allocations`, `daily_reconciliations`, `till_*`, `pos_*`, `sales_transactions`, `branch_revenues`, `custody_accounts`, `remaining_deposit_balances`, `bank_*`.
- **Laundry site:** `laundry_batches.laundry_branch_id`, `towel_*`.
- **Branch data scope:** `BranchScope` / `inventory_access_scope_branches`.
- **Retired supply links:** `warehouse_branch_supplies`, kept as history.

The `branch_id` columns stay as they are. Renaming them would rewrite historical attribution, so the rename is a UI-only change (§5).

## 3. Why a new column and not `Warehouse.branch_id`

`warehouses.branch_id` is ownership. It is tied to `kind = 'branch'` by the check constraint
`warehouses_branch_only_for_branch_kind`, frozen after classification, and read by:
- attribution: `IssueAttribution#owner`, `StockIssue` legacy rule, `stock_issues/show`
- access: `Inventory::WarehouseAccess` `branch_warehouse`
- reports: `ReportBranches`, `BranchComparison`, `ProductAvailabilityOverview`, `AvailabilityReconciliation`, `ProductsController#branch_restricted_warehouse`

Reusing it for the link would silently re-attribute Stock Issues and widen `branch_warehouse` access every time a Location form is saved.

**Chosen:** a nullable `warehouses.associated_branch_id` (FK → `branches`, no cascade).
- The column on `warehouses` gives a warehouse at most one location.
- The partial unique index `index_warehouses_one_per_associated_branch` gives a location at most one warehouse.

A join table would need the same two unique indexes plus a third row per link. It brings no extra integrity, so it was not chosen.

Database-level rules (PR B):

| Rule | Enforcement |
|---|---|
| One warehouse per location | partial unique index on `associated_branch_id` |
| One location per warehouse | single column |
| Same business | trigger `warehouses_association_same_business` (the branch's `business_id` must equal the warehouse's) |
| Transit warehouse never associated | check `warehouses_transit_never_associated` |
| An owned warehouse may be associated only with its owner | check `warehouses_owned_associated_only_with_owner`: `kind <> 'branch' OR associated_branch_id IS NULL OR associated_branch_id = branch_id` |
| A location with an associated warehouse cannot be deleted | FK without `ON DELETE`, plus the explicit `DeleteBranch` refusal (PR D) |

## 4. Dependency map (what relied on "every branch has a warehouse")

| Code path | Relies on | Decision |
|---|---|---|
| `OrganizationAccess::CreateBranch` / `UpdateBranch` / `ReactivateBranch` → `BranchProvisioning.provision!` → `WarehouseManager#provision_branch_warehouse` | auto-provisioning | **Retired (PR D).** No warehouse is ever created by the location lifecycle. |
| `UpdateBranch` → `BranchProvisioning.rename!` | owned warehouse named "<Branch> – المخزن" | **Kept** for owned (legacy) warehouses only. An associated warehouse that isn't owned is never renamed. |
| `DeleteBranch` → `BranchProvisioning.release!` → deletes the empty owned warehouse | auto-provisioning | **Replaced (PR D).** A location is never deleted together with a warehouse. A location that owns a warehouse, or has one associated, is refused with the exact blocker. |
| `Inventory::BranchWarehouseBackfill` + `inventory:backfill_branch_warehouses` | every branch must get a warehouse | **Withdrawn (PR D).** It was never executed. PR G's read-only association plan replaces it. |
| `Laundry::LaundryBatchService#consumption_warehouse`, `BatchMaterialConsumer#own_laundry_warehouse?` | owned laundry warehouse | **Association (PR E).** No association: consumption is refused with an instruction. There is no fallback to central, to another location's warehouse, or to a lookup by name. The `record_batch_consumption` warehouse scope is still required. |
| `Inventory::IssueAttribution`, `StockIssue` legacy rule | ownership | **Unchanged.** Association never makes a warehouse "owned"; an associated central warehouse still needs a beneficiary. |
| `Inventory::WarehouseAccess` `branch_warehouse` | ownership | **Unchanged** (Sales-only, owned warehouse). Association grants nothing. |
| `ReportBranches`, `BranchComparison` (+ export), `ConsumptionLedger#totals_by_branch_warehouse` | ownership + ledger attribution | **Unchanged** (PR F verifies; labels only). |
| `ProductAvailabilityOverview`, `AvailabilityReconciliation#branch_rows`, `ProductsController#branch_restricted_warehouse` | `kind_branch?` grouping | **Unchanged** (display grouping by ownership). |
| `Finance::Reports::BranchProfitability` (Sales rows, inactive Sales with costs, one non-Sales operational row of inventory cost only) | `branch_type` + ledger attribution | **Unchanged** (PR F verifies; labels only). |
| `WarehouseManager#build_for_location` (central only, builds without saving), `#classify` (kind NULL → central / branch) | — | **2026-12-03:** independent creation (the Warehouses page) is removed; a warehouse is created only from a Location's Create / Edit page, inserted already associated with it (§9). Classification is still the only path to ownership. |

## 5. Terminology (PR C / PR F)

UI only. Keys, routes, classes, columns and params keep "branch".

| Term | English | Arabic |
|---|---|---|
| Branches | Locations | المقرات |
| Branch | Location | مقر |
| Branch Type | Location Type | نوع المقر |
| Branch Manager | Location Manager | مدير المقر |
| Associated Warehouse | Associated Warehouse | المخزن المرتبط |
| Branch Warehouse (owned) | Location Warehouse | مخزن المقر |

Renamed by namespace, never by global replace:
- the location management pages (`admin.branches.*`)
- navigation, the location type labels, and the permission names and descriptions for location management
- the inventory and finance report filters and columns where "branch" means the site

Attendance, payroll and finance screens where "branch" is a workplace term in approved report wording are listed in PR F as a follow-up, not renamed blindly.

## 6. Security rules

- Linking or creating requires `BranchPolicy#update?` (`manage_branches`); creating also requires `WarehousePolicy#create?`. The service re-checks both under the locks. Ids are always resolved inside the actor's business, so a forged location or warehouse id is "not found".
- Association never changes `Inventory::WarehouseAccess`, any role scope, or any report scope. Specs pin that a user scoped to a location gains no warehouse through association, and that the creator of a warehouse gains no access to it.
- The Location page shows the associated warehouse's **name only**, never stock.
- The Location form **never lists existing warehouses**. Its only choices are "No warehouse" (no change) and "Create a new warehouse". A Location that has a warehouse shows it read-only (§9).
- Concurrency: business → Location (`FOR NO KEY UPDATE`) → warehouse row locks (the branch lifecycle order, shared with the P0 rollout). The unique index is the final guard; a lost race is a clear refusal (`location_has_warehouse` / `warehouse_taken`).
- Every write is audited fail-closed (`log_audit!`): `create` (source `location`) and `associate_location` for a new warehouse; `associate_location` (source `rollout_pairs`) for a P0 link. An audit failure rolls the write back. There is no `dissociate_location` path any more; earlier `dissociate_location` entries remain as history.

## 7. Delivery

| PR | Scope |
|---|---|
| A | This document. Behaviour that must survive is already pinned by `branch_warehouse_provisioning_spec`, `issue_attribution_spec`, `permission_warehouse_scope_spec`, `warehouse_access_provider_spec`, `branch_comparison*_spec`, `laundry_batch_service_spec`, `batch_material_consumer_spec`. |
| B | Schema + `Inventory::LocationWarehouseAssociation` + `OrganizationAccess::LocationWarehouse` contract + specs (uniqueness, cross-business, owner rule, transit, concurrency, audit, no access granted). |
| C | Location Create/Edit/Show UI with the optional warehouse selector (its list of existing warehouses was removed by #187); Locations terminology (EN/AR). |
| D | Provisioning retired; deletion lifecycle; backfill withdrawn. |
| E | Laundry consumption from the associated warehouse only. |
| F | Inventory / Finance / report verification and labels. |
| G | Read-only association plan (`inventory:location_warehouses:plan`), gated apply task (not executed), rollout runbook. |
| #187 | Warehouses created only from a Location, already associated; the association made immutable (R-e): no unlink, move, replace or selection of an existing warehouse. |
| #191 (P0) | Explicit-pairs rollout (`PAIRS=location:warehouse,…`): the only path that links a legacy warehouse. One transaction per batch; not executed in any environment yet. |

## 8. Earlier open decisions (superseded)

The open decisions first recorded here (O1 ownership for new locations, O2 never-used legacy locations, O3 existing
data) are superseded by the approved decisions D1–D5 and their O1–O3, and by R-a … R-e and Q1 … Q4:
`docs/architecture/warehouse-location-canonical-link.md` and `docs/architecture/warehouse-retirement.md`. In short:
existing data is linked only by P0 with explicit, approved pairs (Q3); the association becomes canonical after P0 + P1
(D1); a Location that owns a legacy warehouse cannot be deleted, only deactivated.

## 9. Warehouses are created only from a Location; the association is immutable (2026-12-03, R-e)

A warehouse can no longer be created on its own. The Location Create / Edit form offers **Create a new warehouse**
under Associated Warehouse, with an optional name (default `<Location name> – المخزن`), only to a Location that has no
warehouse. Once a Location has a warehouse, the form shows it read-only.

| Rule | How it is enforced |
|---|---|
| No independent creation | `/inventory/warehouses/new` and `POST /inventory/warehouses` are gone (no route, no action). `WarehouseManager` has no public `create`; `#build_for_location` only builds an unsaved central warehouse. |
| One entry point | `Inventory::LocationWarehouseAssociation#create_for` is the only caller of `#build_for_location`. Under the business → Location locks it refuses a Location that already has a warehouse, then **inserts the warehouse with `associated_branch_id` already set** and audits it, in one savepoint. Pinned by `spec/architecture/warehouse_creation_paths_spec.rb`. |
| Who may create | `manage_branches` (`BranchPolicy#update?`) **and** a warehouse-management permission (`WarehousePolicy#create?`), both re-checked in the service. The option is shown only to users who hold both. |
| No silent replacement | A Location that already has a warehouse is refused (`location_has_warehouse`). A Location that still **owns an unlinked legacy warehouse** is refused too (`location_owns_unlinked_warehouse`): that warehouse must be linked by P0 first, or it would be left without a Location for good. The form names the blocking warehouse. |
| Immutable | No unlink, move or replace path exists. A blank form choice changes nothing; any warehouse id from the form is refused (`association_immutable`). `#call` refuses a blank warehouse and a Location that already has one; the architecture spec fails if app code clears `associated_branch_id`. A database guard (trigger `warehouses_association_set_once`) is planned in the retirement series (M1), not implemented. |
| Legacy warehouses | Linked only through the P0 rollout (#191), which calls `#call` with explicit, approved pairs. Nothing is inferred from names or ownership. |
| No automatic access | The new warehouse is **central** (not owned): ownership would feed the Sales-only `branch_warehouse` scope. Access stays with each role's warehouse scopes. |
| Audit | `create` (source `location`, the location's id and name), then `associate_location`, both fail-closed. |
| Existing data | Untouched: no migration, no backfill, no reclassification. Historical warehouses, movements and audit entries are unchanged. |
| A wrong link | No application path can undo it; it needs a separately approved, audited data fix. |

The one other creation path is the system's own in-transit warehouse (`Inventory::TransitWarehouse.for!`), which is never associated with a location. `lib/tasks/laundry.rake` no longer creates a warehouse. `db/seeds.rb` (development data only) is unchanged.

Not implemented yet (separate approval each): P1 parity protection; retirement (R1–R6), after which "Create a new warehouse" will also be offered when the Location's only warehouses are retired; the database guards M1 / M2.
