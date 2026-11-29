# Product availability per warehouse (ProductWarehouseSetting).
#
# record: a ProductWarehouseSetting (an existing pair), a Warehouse (adding a
# product there), or the class (collection gate). Every record check requires
# the user's business AND a warehouse inside the user's inventory warehouse
# scope (User#inventory_warehouse_ids — nil = every warehouse of the business,
# an Array — possibly empty — = exactly those).
#
# Changing availability is warehouse administration (2026-11-29): Manage
# Warehouses, in its own warehouse scope. manage_products / manage_inventory
# never grant it. Owners pass every can?.
class ProductWarehouseSettingPolicy < ApplicationPolicy
  AVAILABILITY = Inventory::WarehousePermissions::PRODUCT_AVAILABILITY
  VISIBLE      = Inventory::WarehousePermissions::AVAILABILITY_VISIBLE

  def show?        = VISIBLE.any? { can?(_1) } && reachable?(VISIBLE)
  def manage?      = AVAILABILITY.any? { can?(_1) } && reachable?(AVAILABILITY)
  def bulk_manage? = AVAILABILITY.any? { can?(_1) }
  # The read-only reconciliation report (Phase 2): for the people who decide
  # availability; it lists only the user's reachable warehouses.
  def reconciliation? = AVAILABILITY.any? { can?(_1) }

  class Scope < ApplicationPolicy::Scope
    def resolve
      for_accessible_warehouses(scope.where(business_id: user.business_id),
                                permissions: (VISIBLE + Inventory::WarehousePermissions::STOCK_VALUATION).uniq)
    end
  end

  private

  def reachable?(permissions)
    warehouse_id, business_id =
      case record
      when ProductWarehouseSetting then [ record.warehouse_id, record.business_id ]
      when Warehouse               then [ record.id, record.business_id ]
      else return false
      end
    return false if business_id.nil? || business_id != user.business_id

    ids = user.inventory_warehouse_ids(*permissions)
    ids.nil? || ids.include?(warehouse_id)
  end
end
