# D1 switch — Location reads through the association

Decision D1 (`docs/architecture/warehouse-location-canonical-link.md`, PR #190): `warehouses.associated_branch_id` becomes the canonical warehouse → Location link **in an environment** only after:

- P0, the explicit-pairs association rollout, has run there;
- P1, the parity protection, is validated there.

Until then, any reader that resolves a warehouse's Location through the association would show a wrong or empty Location. For example, an owned legacy warehouse that is not linked yet would show "—". So every such reader is gated by one switch.

| | |
|---|---|
| Environment variable | `INVENTORY_LOCATION_ASSOCIATION_READS=1` (any other value, or unset, means **off**) |
| Configuration | `Rails.configuration.x.inventory.location_association_reads`, set in `config/initializers/inventory_location_association_reads.rb` |
| Code asks | `Inventory::LocationAssociationReads.enabled?`, the one place; search for it to find every gated reader |
| Default | **off** in every environment |

## Gated readers

| Reader | Off (default) | On |
|---|---|---|
| Warehouses index, **Location** column (`InventoryHelper#warehouse_location_label`, `Inventory::WarehousesController#index` preload). PR #189. | The legacy owner (`kind "branch"` + `branch_id`), exactly as before. "—" for central and unclassified warehouses. | The associated Location (`associated_branch_id`). "—" when there is none. |

Later readers (P2–P4) are added to this table in their own PRs.

## What the switch never changes

- **Data:** it never writes.
- **Ownership:** `kind` and `branch_id` are never changed.
- **The association:** never changed.
- **Access:** association grants no access, whatever the switch says (D2).
- **Attribution:** D3, D3b and D3c are unaffected.

The switch changes only what a gated reader displays or resolves.

## Turning it on

Turning the switch on is a deploy-time configuration change for **one** environment. It needs its own explicit approval, given only after both of these hold in that environment:

1. P0 has run there, and its verification is recorded.
2. P1 has been validated there.

Design approval and merging this code are **not** permission to turn it on.

To turn it off again, unset the variable and restart. No data is involved.
