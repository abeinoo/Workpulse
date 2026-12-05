# D1 (docs/architecture/warehouse-location-canonical-link.md): the
# per-environment switch for readers that resolve a warehouse's Location
# through the association (warehouses.associated_branch_id) instead of the
# legacy ownership (kind "branch" + branch_id).
#
# OFF by default. Turn it on in an environment (INVENTORY_LOCATION_ASSOCIATION_READS=1)
# only with its own approval, after the explicit-pairs association rollout (P0)
# has run there and the parity protection (P1) is validated there. It changes
# what is DISPLAYED / RESOLVED only — never data, ownership or access.
# Read it through Inventory::LocationAssociationReads.enabled?.
Rails.application.config.x.inventory.location_association_reads = ENV["INVENTORY_LOCATION_ASSOCIATION_READS"] == "1"
