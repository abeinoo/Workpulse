# Composition root for the OrganizationAccess::LocationWarehouse contract:
# Organization & Access defines it (a Location's optional associated
# warehouse), Inventory & Purchasing implements it. Wired here so neither
# domain names the other (module-boundaries.md §12.1). to_prepare re-registers
# after a code reload in development.
Rails.application.config.to_prepare do
  OrganizationAccess::LocationWarehouse.register(Inventory::LocationWarehouseAssociation)
end
