# Warehouses as catalogue (2026-11-29): view_warehouses is read-only;
# manage_warehouses creates, and edits / classifies / deletes inside its own
# warehouse scope. manage_inventory keeps its reach.
# Scope (operational: availability, the warehouse manager's own lookups) is
# unchanged — the Warehouses pages use CatalogScope.
class WarehousePolicy < ApplicationPolicy
  def index?   = Inventory::WarehousePermissions::VIEW_WAREHOUSES.any? { can?(_1) }
  # The system transit warehouse is never shown, edited, classified or
  # removed as a warehouse (it is left out of Scope too).
  def show?    = index? && operational_record?

  # Creating a warehouse is company-wide inventory structure: manage_warehouses
  # or manage_inventory (approved 2026-11-27 / 2026-11-29). A new warehouse is reachable by nobody but the owner
  # until it is added to a role permission's Selected Warehouses (or is the
  # branch warehouse of someone's shift branch), so creating one grants no
  # access. Branch warehouses (every branch type) are provisioned by the branch
  # lifecycle, not through this gate.
  def create?  = Inventory::WarehousePermissions::MANAGE_WAREHOUSES.any? { can?(_1) }

  # Classifying, editing and deleting act on ONE warehouse: manage_warehouses
  # or manage_inventory, and the warehouse inside the own warehouse scope of
  # a manage permission the user holds (MANAGE_WAREHOUSES; never a view one).
  def classify? = create? && operational_record? && managed_warehouse?
  def update?   = create? && operational_record? && managed_warehouse?
  def destroy?  = update?

  # The warehouses a user reaches for product availability (the warehouse
  # Products tab, the product page's availability card and overview): those
  # who view or manage availability, and the product page's stock viewers.
  class Scope < ApplicationPolicy::Scope
    def resolve
      # Never the system transit warehouse (Warehouse.operational).
      for_accessible_warehouses(scope.for_business(user.business).operational, column: :id,
                                permissions: (Inventory::WarehousePermissions::AVAILABILITY_VISIBLE +
                                              Inventory::WarehousePermissions::STOCK_VALUATION).uniq)
    end
  end

  # The Warehouses pages and warehouse management: the warehouses any of
  # VIEW_WAREHOUSES reaches for the user (each permission in its own scope).
  class CatalogScope < ApplicationPolicy::Scope
    def resolve
      for_accessible_warehouses(scope.for_business(user.business).operational, column: :id,
                                permissions: Inventory::WarehousePermissions::VIEW_WAREHOUSES)
    end
  end

  private

  # `record` may be the class itself for a bare permission check.
  def operational_record? = !record.is_a?(Warehouse) || record.operational?

  def managed_warehouse?
    return true unless record.is_a?(Warehouse)
    return false unless record.business_id == user.business_id

    ids = user.inventory_warehouse_ids(*Inventory::WarehousePermissions::MANAGE_WAREHOUSES)
    ids.nil? || ids.include?(record.id)
  end
end
