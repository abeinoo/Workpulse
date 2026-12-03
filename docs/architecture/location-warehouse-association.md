# Locations (مقرات) and the optional Location ↔ Warehouse association

Status: **approved design** (owner decisions 2026-12-03), delivered in PRs A–G (see §7).
Supersedes the "every branch type owns exactly one warehouse" provisioning rule of PR #168 (2026-12-02).

## 1. The model in one paragraph

A **Location** (UI: "Location" / «مقر»; internally still the `Branch` model and the `branches` table) is an
operational site of a business with an existing type (`Branch#branch_type`: sales, laundry, warehouse, HQ,
maintenance, other, …). A Location may be **associated** with zero or one Warehouse, and a Warehouse with zero or
one Location. Association is **not ownership** and **grants no access**. Creating a Location never creates a
Warehouse. Changing its type never creates, deletes or re-associates one.

## 2. Five concepts that must not be merged

| Concept | Where it lives | What it means | Who writes it |
|---|---|---|---|
| **Location** | `branches` (+ `branch_type`) | The site itself: type, address, manager, POS terminals, geofence, active flag. | `OrganizationAccess::CreateBranch` / `UpdateBranch` / `DeactivateBranch` / `ReactivateBranch` / `DeleteBranch` |
| **Warehouse ownership** (legacy) | `warehouses.kind = 'branch'` + `warehouses.branch_id` | The warehouse **is** the branch's own stock point. This drives Stock Issue owner attribution, the Sales-only `branch_warehouse` access scope, Branch Comparison's own warehouse and the report branch filter. It never changes once set (`Warehouse#structural_identity_unchanged`). | Classification only (`WarehouseManager#classify`, audited). Provisioning is retired by PR D. |
| **Location ↔ Warehouse association** (new) | `warehouses.associated_branch_id` | Optional operational link, chosen on the Location form. Drives **Laundry consumption** (PR E) and the Location page display. Nothing else. | `Inventory::LocationWarehouseAssociation` only, through the `OrganizationAccess::LocationWarehouse` contract |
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

Reusing it for an optional, editable link would silently re-attribute Stock Issues and widen `branch_warehouse` access every time a Location form is saved.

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
| `WarehouseManager#create_for_location` (central only), `#classify` (kind NULL → central / branch) | — | **2026-12-03:** independent creation (the Warehouses page) is removed; a warehouse is created only from a Location's Create / Edit page and associated with it in the same transaction (§9). Classification is still the only path to ownership (see §8, O1). |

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

- Associating or unlinking requires `BranchPolicy#update?` (`manage_branches`). The service re-checks it under the lock. Ids are always resolved inside the actor's business, so a forged location or warehouse id is "not found".
- Association never changes `Inventory::WarehouseAccess`, any role scope, or any report scope. Specs pin that a user scoped to a location gains no warehouse through association.
- The Location page shows the associated warehouse's **name only**, never stock.
- The selector lists active operational warehouses of the business that are not associated with another location and not owned by another location, plus the current one.
- Concurrency: business → branch → warehouse row locks (the branch lifecycle order). The unique index is the final guard; a lost race is a clear refusal.
- Every association change is audited fail-closed (`log_audit!`, action `associate_location` / `dissociate_location`, old and new location). The column is overwritten in place, so the audit entry is the only history.

## 7. Delivery

| PR | Scope |
|---|---|
| A | This document. Behaviour that must survive is already pinned by `branch_warehouse_provisioning_spec`, `issue_attribution_spec`, `permission_warehouse_scope_spec`, `warehouse_access_provider_spec`, `branch_comparison*_spec`, `laundry_batch_service_spec`, `batch_material_consumer_spec`. |
| B | Schema + `Inventory::LocationWarehouseAssociation` + `OrganizationAccess::LocationWarehouse` contract + specs (uniqueness, cross-business, owner rule, transit, concurrency, audit, no access granted). |
| C | Location Create/Edit/Show UI with the optional warehouse selector; Locations terminology (EN/AR). |
| D | Provisioning retired; deletion lifecycle; backfill withdrawn. |
| E | Laundry consumption from the associated warehouse only. |
| F | Inventory / Finance / report verification and labels. |
| G | Read-only association plan (`inventory:location_warehouses:plan`), gated apply task (not executed), rollout runbook. |

## 8. Decisions still open (owner)

- **O1 — Ownership for new locations.** Without provisioning, a new Sales location never gets an owned warehouse. Its `branch_warehouse` scope therefore resolves to no warehouse, and issues from its associated warehouse need an explicit beneficiary. Classification can only turn an *unclassified* warehouse into an owned one, and creation (from a Location) makes central warehouses only. Options:
  - (a) keep it this way (the explicit beneficiary is the rule);
  - (b) add an audited "make this associated warehouse the location's own" action;
  - (c) let `branch_warehouse` resolve through association, which changes decision C ("association does not grant access") and is not implemented.
- **O2 — Never-used legacy locations that own an empty provisioned warehouse** can no longer be deleted together with it. They stay deactivatable. Deleting such a warehouse first is a separate warehouse action.
- **O3 — Existing data.** See PR G's plan output. Nothing is associated until the apply task is approved and run.

## 9. Warehouses are created only from a Location (2026-12-03)

A warehouse can no longer be created on its own. The Location Create / Edit form offers **Create a new warehouse** under Associated Warehouse, with an optional name (default `<Location name> – المخزن`).

| Rule | How it is enforced |
|---|---|
| No independent creation | `/inventory/warehouses/new` and `POST /inventory/warehouses` are gone (no route, no action). `WarehouseManager#create` is replaced by `#create_for_location`, which refuses without a persisted location of the actor's business inside an open transaction. |
| One entry point | `Inventory::LocationWarehouseAssociation#call` with the contract's `NEW_OPTION` is the only caller of `#create_for_location`. It creates and associates in one savepoint, under the business → location → warehouse locks. Pinned by `spec/architecture/warehouse_creation_paths_spec.rb`. |
| Who may create | `manage_branches` (the Location form, `BranchPolicy#update?`) **and** a warehouse-management permission (`WarehousePolicy#create?`), both re-checked in the service. The option is shown only to users who hold both. |
| No automatic access | The new warehouse is **central** (not owned): ownership would feed the Sales-only `branch_warehouse` scope. Access stays with each role's warehouse scopes. |
| Audit | `create` (source `location`, the location's id and name), then `associate_location`, both fail-closed. |
| Existing data | Untouched: no migration, no backfill, no reclassification. |

The one other creation path is the system's own in-transit warehouse (`Inventory::TransitWarehouse.for!`), which is never associated with a location. `lib/tasks/laundry.rake` no longer creates a warehouse. `db/seeds.rb` (development data only) is unchanged.

