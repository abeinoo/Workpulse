# Warehouse lifecycle: creation within a Location, retirement (design, rev 2)

Status: **design for review. Nothing here is implemented.**
Decisions R-a … R-e were approved on 2026-12-03.
Builds on `docs/architecture/location-warehouse-association.md`.

## 1. Invariants (approved)

1. Every operational warehouse belongs to exactly one Location (`warehouses.associated_branch_id`).
   - The system Transit Warehouse is the only exception.
2. A Location has zero or one **in-service** warehouse (`active` or `inactive`).
   - Over time it may have any number of **retired** warehouses.
3. The only lifecycle paths are:
   - creation within a Location;
   - normal operation (`active` ⇄ `inactive`, unchanged);
   - permanent retirement.
4. A warehouse is never relocated (R-e).
   - Its Location is set at creation, or by the approved one-time association rollout for legacy warehouses, and never changes afterwards.
5. Retirement:
   - is final (R-c);
   - deletes nothing and resets nothing;
   - keeps the Location link, the legacy ownership fields (`kind`, `branch_id`), every movement and document, and every audit entry.
6. Association, creation and retirement never grant access. Access stays with each role's explicit warehouse scopes (R-b).

## 2. Approved decisions

| | Decision |
|---|---|
| R-a | Only `manage_branches` may retire, for the warehouse's own Location. Warehouse-management or `manage_inventory` permissions are not a substitute. Owners keep their usual rights. |
| R-b | Existing access scopes are kept, so authorized users can read the history. A retired warehouse cannot be used in any new transaction and cannot be chosen in any new scope selection. |
| R-c | Final. No un-retire. `retired` never changes to `active` or `inactive`. The Location may then create a new warehouse. |
| R-d | A void or cancel whose reversal would post a movement in a retired warehouse is refused, in the application and in the database. Other document operations are unaffected. |
| R-e | No relocation. The association cannot be changed through the Location form or any endpoint. |

## 3. Schema (migration M1: safe on current data, reversible)

| Object | Definition | Purpose |
|---|---|---|
| `warehouses.retired_at` | `timestamptz NULL` | When it was retired (the actor and the reason are in the audit entry). |
| check `warehouses_status_known` | `status IN ('active','inactive','retired')` | There is no status check today. |
| check `warehouses_retired_has_location` | `status <> 'retired' OR associated_branch_id IS NOT NULL` | Only a warehouse linked to a Location can be retired. |
| check `warehouses_retired_at_matches_status` | `(status = 'retired') = (retired_at IS NOT NULL)` | |
| index `index_warehouses_one_in_service_per_location` | unique `(associated_branch_id) WHERE associated_branch_id IS NOT NULL AND status <> 'retired'` | Replaces `index_warehouses_one_per_associated_branch`. It is created before the old index is dropped, in the same migration. |
| trigger `warehouses_retired_is_final` (BEFORE UPDATE) | when `OLD.status = 'retired'`, refuse any change to `status`, `retired_at`, `associated_branch_id`, `business_id`, `kind`, `branch_id` | R-c and R-e for retired rows. |
| trigger `warehouses_association_set_once` (BEFORE UPDATE OF associated_branch_id) | refuse when `OLD.associated_branch_id IS NOT NULL` | R-e: the association is never changed or cleared once set. |
| function `reject_non_operational_warehouse_reference(cols…)` | replaces `reject_transit_warehouse_reference`: refuses `kind = 'transit'` (as today) **or** `status = 'retired'` | Existing `*_operational_warehouse_only` triggers (`INSERT OR UPDATE OF warehouse_id`). Finishing or cancelling an old document still works. |
| trigger `inventory_movements_no_retired_warehouse` (BEFORE INSERT) | refuse any movement whose warehouse is retired, **reversals included** | R-d at the database level. |
| check `warehouses_transit_always_active` | unchanged | The transit warehouse can never be retired. |

Notes:
- **`down`** restores the old index and the old trigger function, drops the new objects, and **refuses** if any retired row exists or if dropping would break uniqueness.
- **`warehouses_association_set_once`** still lets the legacy rollout link #2–#4 once (NULL → owner). After that, nothing can change a link.
- **Migration M2** comes later, after the approved data cleanup and a zero-violation read-only check on Development and on Production. It adds `CHECK (kind = 'transit' OR associated_branch_id IS NOT NULL)`, first `NOT VALID`, then `VALIDATE`. It is not part of M1, because an `UPDATE` of an unlinked legacy row would fail it.

## 4. Lifecycle and status

| Status | Meaning | Location's slot | New transactions | New scope selections | Change to |
|---|---|---|---|---|---|
| `active` | in service | occupied | yes | yes | `inactive`, `retired` |
| `inactive` | temporarily paused (existing) | occupied | no | no (proposed, Q4) | `active`, `retired` |
| `retired` | permanently out of service | **free** | no (DB-enforced) | no | — (final) |

## 5. Authorization matrix

| Action | Who | Checks |
|---|---|---|
| Retire a warehouse | **`manage_branches`** (owners implicitly) | `BranchPolicy#update?` on the warehouse's **associated Location**, loaded inside the actor's business. A new `BranchPolicy#retire_warehouse?` delegates to it, so a narrower rule can be added later. `manage_inventory`, `manage_warehouses` and any warehouse-management permission are **not** accepted. The warehouse must be found within the business; transit and other businesses' warehouses are "not found". |
| See the Retire action | the same | Shown on the Location page (and on the Warehouse page to users who also pass the check). |
| Create a replacement | `manage_branches` **and** warehouse creation (`WarehousePolicy#create?`) | Unchanged from #187. Allowed only when the Location has no in-service warehouse. |
| Edit name, description, status (`active` ⇄ `inactive`) | unchanged (`WarehousePolicy#update?`) | Refused for a retired warehouse: the policy plus the database trigger. |
| Delete a warehouse | unchanged (`WarehousePolicy#destroy?`, never-used only) | Unaffected. A retired warehouse always has history, so it is never deletable. |
| Change or clear a Location link | **nobody** (R-e) | Removed from the form and the service; the database trigger refuses it. |
| View a retired warehouse and its history | unchanged | Catalogue scope and role warehouse scopes, as kept (R-b). |
| Void / cancel a document touching a retired warehouse | unchanged permissions | Additionally refused when the reversal would post a movement in a retired warehouse (R-d). |

**Note on "the specific Location" (Q1):** `manage_branches` is business-wide today. It is not in `BRANCH_SCOPABLE_PERMISSIONS` and `BranchPolicy` has no per-Location scope. Today the check therefore means "a Location of the actor's business that `BranchPolicy#update?` allows". The service always checks against the warehouse's own Location record, so a per-Location scope for `manage_branches`, if one is ever added, would apply automatically.

## 6. Queries and selectors

- **New scope:** `Warehouse.in_service` = `status <> 'retired'`. The existing `.active` still means "may take new stock", and retired rows are never active.
- **Location contract** (`OrganizationAccess::LocationWarehouse`): "the Location's warehouse" is its in-service one. A new read, `history_for(branch:)`, lists the retired ones for the Location page.
- **Each of the ~20 inventory call sites** that use `.operational` without `.active` is classified, and the list is pinned by an architecture spec:
  - **Selection → `.operational.in_service`:** the role warehouse-scope picker and bulk scope; product availability management; purchase-request candidates; transfer source and destination lists; Laundry's consumption warehouse; low-stock queries.
  - **History → unchanged (retired included where it has activity):** Movement Summary, Branch Comparison and export, consumption ledger, stock levels and valuation for past dates, document pages, warehouse pages.
- **Warehouses page:** retired warehouses are hidden from the default list and shown under a **Retired** filter. Their page is read-only: history, movements, documents, and a retirement banner with the date, actor and reason.
- **Access resolution** (`Inventory::WarehouseAccess`, `User#inventory_warehouse_ids`) is unchanged (R-b). Operations are refused by status (R-b), not by access.

## 7. Retirement safety check: `Inventory::WarehouseRetirementCheck`

It is read-only. It returns blockers with counts and references, and it is run again under the lock by the retirement service.

| Blocker | Condition |
|---|---|
| `stock_balance` | any product's signed balance ≠ 0, negative included (`StockLevels::SIGNED_SUM`) |
| `open_transfers` | as source or destination: `draft`, `pending_approval`, `approved`, `awaiting_dispatch`, `in_transit`, `discrepancy` |
| `open_issues` | `draft`, `pending_approval`, `approved` (reserves stock) |
| `draft_receipts` | goods receipts `draft` |
| `open_counts` | stock counts `draft`, `in_progress`, `completed` |
| `open_purchase_requests` | `draft`, `pending_approval`, `approved`, `partially_received`, by `purchase_requests.warehouse_id` **or** a line's `source_warehouse_id` |
| `draft_imports` | stock-issue import batches `draft` |
| structural | transit; no Location; already retired; Location of another business |

**Completeness:** a spec iterates over `WarehouseManager::REFERENCES`, the list of every foreign key to `warehouses` (already pinned). Each one must be classified as a blocker or as history, so a new referencing table fails until it is classified.

## 8. Retirement service: `Inventory::WarehouseRetirement#call(warehouse_id:, reason:)`

1. The reason is required, at most 500 characters.
2. Locks: business, then the associated Location (`FOR NO KEY UPDATE`, the location lifecycle order), then the warehouse `FOR UPDATE`.
   - A concurrent movement or document takes a key-share lock on the warehouse row through its foreign key.
   - It therefore either committed before the check (and blocks retirement) or waits and is then refused by the M1 triggers.
3. Inside the lock:
   - authorization (§5);
   - `WarehouseRetirementCheck`;
   - the warehouse is in service and linked to the Location.
4. Write:
   - `status = 'retired'`, `retired_at = now()`; nothing else;
   - `log_audit!(action: "retire_warehouse")`, fail-closed, with:
     - the actor;
     - the Location (id, name, type) and the warehouse (id, name, kind, owner);
     - the reason;
     - a snapshot: movement count, last movement date, document counts by type.
5. The service never deletes, never posts a movement, and never changes documents, settings or access scopes.

Through the Location contract, the Location page calls it as `retire!(branch:, actor:, reason:)`. Organization & Access still never names Inventory.

## 9. Reversal and void paths (R-d)

Every movement writer was reviewed:

| Path | What it posts | Behaviour with a retired warehouse |
|---|---|---|
| `Inventory::DocumentVoider` (stock issue, stock transfer, stock adjustment) | `reason: "reversal"` rows in the document's warehouses (both ends of a transfer) | **Application:** before writing, the voider loads the warehouses its reversal would touch, under its existing locks. If any is retired it refuses with "cannot void: \<warehouse\> was retired on \<date\>". **Database:** `inventory_movements_no_retired_warehouse`. |
| `Inventory::GoodsReceiptVoider` (through DocumentVoider) | reversal OUT of the receipt's warehouse; settlement reversal (no movement) | Same refusal. The settlement reversal is a finance step, but it belongs to the same void, so the whole void is refused. |
| `Inventory::StockCountReopener` | reversal of the count's adjustment | Same refusal (it goes through the voider). |
| Transfer cancel or reject before dispatch | no movement | Unaffected. Retirement is blocked while the transfer is open anyway. |
| Transfer receive or discrepancy resolution | movements in the destination and transit | Cannot arise: retirement is blocked while the transfer is open. Also guarded by the trigger. |
| Posters (receipt, issue, adjustment, transfer, Laundry `BatchMaterialConsumer`) | forward movements | Already refused for non-active warehouses (`InventoryMovement#warehouse_active_for_new_stock`), and now also by the trigger. |
| `InventoryMovement#warehouse_active_for_new_stock` | model guard | Exempts reversals only for **`inactive`** warehouses, never for `retired`. |
| Cancelling a draft or pending document, editing descriptive fields, settlement-only finance actions on a receipt that is not voided | no movement | Unaffected. |

## 10. Creation within a Location and replacement

- **"Create a new warehouse"** (#187) is offered only when the Location has **no in-service** warehouse: none yet, or only retired ones.
  - The warehouse is inserted with `associated_branch_id` already set (one statement).
  - The new unique index forbids a second in-service warehouse; a race spec proves it.
- **Default name:** `«<Location> – المخزن»`, or `… (2)`, `(3)`… when that name is already used. Names are unique per business, retired warehouses included. A retired warehouse's name never changes.
- **The Location form** no longer offers "No warehouse", replacement, or selection of an existing warehouse (R-e).
  - With an in-service warehouse: shown read-only, with **Retire warehouse** and **Previous warehouses**.
  - Without one: "Create a new warehouse", or nothing.
- **`Inventory::LocationWarehouseAssociation`** keeps a single writer role: linking a legacy, unlinked warehouse once, used only by the approved rollout task. Unlink and replace are removed, and the database trigger backs this up.
- **Insert trigger** `warehouses_new_need_location` (BEFORE INSERT): a new row with `kind <> 'transit'` must have `associated_branch_id`. It is safe at any time because existing rows are not checked. It lands with the creation PR, once `WarehousesController#create` is gone (#187).

## 11. Reports and audit

- **History is unchanged.** Movements, issues, receipts, transfers and costs carry their own warehouse and Location attribution, and retired warehouses appear in every report period where they had activity.
- **Audit:** one `retire_warehouse` entry per retirement. Earlier entries are untouched.

## 12. Test plan

**Schema (test database only, up/down/up):**
- each new check and trigger, positive and negative;
- the old index replaced with no gap;
- existing rows unaffected;
- `down` refuses when retired rows exist.

**Authorization:**
- `manage_branches` retires;
- `manage_inventory` alone, `manage_warehouses` alone, and `view_warehouses` are refused;
- an owner retires;
- another business's warehouse is not found;
- a user with both warehouse management and `manage_branches` succeeds through the `manage_branches` path.

**Safety check:**
- one example per blocker, including a negative balance, a `discrepancy` transfer, an approved (reserving) issue, a purchase-request line source and a draft import;
- the completeness spec over `REFERENCES`.

**Retirement service:**
- success: only the status and `retired_at` change, plus one audit entry;
- every refusal writes nothing;
- a failed audit rolls back;
- the reason is required;
- transit is refused;
- already retired is refused.

**Concurrency (two connections):**
- retirement vs a stock-issue posting;
- retirement vs a new receipt;
- retirement vs creating a replacement;
- two replacements at once.

**After retirement (R-b, R-d, R-e):**
- every document type is refused at the service and by the trigger;
- each void path is refused when its reversal touches the retired warehouse;
- voids that do not touch it still work;
- a draft can still be cancelled;
- it is absent from selection lists and the role picker, but present in history reports and on its own page;
- users' warehouse access is identical before and after;
- `retired → active` is refused by the model, service and trigger;
- the association cannot be changed by the form, a crafted request or SQL.

**Replacement:** created after retirement, refused while one is in service, name de-duplication.

**UI:**
- request and system specs for the blocker list, the reason requirement, the Retired filter, and Previous warehouses on the Location page;
- English and Arabic RTL at 390 px.

**Architecture:**
- the classified `.operational` call-site list;
- only `WarehouseRetirement` writes `retired`;
- Organization & Access reaches retirement only through the contract.

## 13. Implementation order (each PR after approval; none merged or deployed without it)

| PR | Content | Migration |
|---|---|---|
| prerequisite | #187 merged; association rollout applied on Development (locations 3, 4, 5), later on Production after deploy and read-only checks | data only, separately approved |
| R1 | M1 schema + model (status, `in_service`, scoped uniqueness, guards) | yes (safe, reversible) |
| R2 | selector / history classification; Location contract in-service + `history_for` | none |
| R3 | reversal guards in the voiders + the model change (R-d) | none |
| R4 | `WarehouseRetirementCheck` + `WarehouseRetirement` + `BranchPolicy#retire_warehouse?` + Location and Warehouse UI | none |
| R5 | Location form without unlink / replace / select (R-e); association service limited to the one-time legacy link; replacement naming; `warehouses_new_need_location` trigger | small |
| R6 | M2: every non-transit warehouse has a Location (after cleanup, zero violations on Development and Production) | yes, separately approved |

## 14. Open questions

- **Q1.** "Access to manage the specific Location": `manage_branches` is business-wide today. Is "any Location of the business that `BranchPolicy#update?` allows" acceptable, or do you want per-Location scoping of `manage_branches`? That would be a separate permission change affecting every Location page.
- **Q2.** Retiring the warehouse of an **inactive** Location: allow it (proposed) or require the Location to be active?
- **Q3.** Under R-e, the runbook's manual step 4b ("associate on the Location Edit page") no longer exists. Should manual associations for legacy warehouses go through the rollout task with an explicit, approved warehouse id per Location (proposed)?
- **Q4.** May an `inactive` warehouse still be chosen in **new** role-scope selections? Today it can. The proposal is to keep that unchanged and exclude only retired ones.
