# One warehouse that a "selected_warehouses" scope allows for one inventory
# permission of one role (the role's permission_scopes hold the scope value;
# this row only lists a selected warehouse). Inventory & Purchasing data:
# written only by Inventory::RoleWarehouseScopes, read by
# Inventory::WarehouseAccess. No association to the role model (an Organization
# & Access internal): the role is named by permission_role_id only.
#
# The database also enforces uniqueness, the same business for role,
# warehouse and row, and never the system transit warehouse
# (db/migrate 20261126120000).
class PermissionRoleWarehouseScope < ApplicationRecord
  belongs_to :business
  belongs_to :warehouse
  include OperationalWarehouseReference
  operational_warehouse :warehouse # never the system transit warehouse

  validates :permission, :permission_role_id, presence: true
  validates :warehouse_id, uniqueness: { scope: %i[permission_role_id permission] }
  validate  :warehouse_scopable_permission
  validate  :warehouse_in_business

  private

  def warehouse_scopable_permission
    errors.add(:permission, :invalid) unless OrganizationAccess::PermissionCatalog.warehouse_scopable?(permission)
  end

  def warehouse_in_business
    errors.add(:warehouse_id, :different_business) if warehouse && business_id && warehouse.business_id != business_id
  end
end
