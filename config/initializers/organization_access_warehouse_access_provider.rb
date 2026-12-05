# Composition root for the OrganizationAccess::WarehouseAccessProvider contract:
# Organization & Access defines it, Inventory & Purchasing implements it. Wired
# here so neither domain names the other (module-boundaries.md §12.1).
# to_prepare re-registers after a code reload in development.
#
# User#inventory_warehouse_ids asks the provider for every configured
# inventory warehouse scope of a role (the only source of warehouse access).
Rails.application.config.to_prepare do
  OrganizationAccess::WarehouseAccessProvider.register(Inventory::WarehouseAccess)
end
