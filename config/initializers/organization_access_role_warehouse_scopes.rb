# Composition root for the OrganizationAccess::RoleWarehouseScopes contract:
# Organization & Access defines it, Inventory & Purchasing implements it.
# to_prepare re-registers after a code reload in development.
Rails.application.config.to_prepare do
  OrganizationAccess::RoleWarehouseScopes.register(Inventory::RoleWarehouseScopes)
end
