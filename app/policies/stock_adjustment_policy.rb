class StockAdjustmentPolicy < ApplicationPolicy
  # view_stock_adjustments (2026-11-29) or the manage_inventory umbrella.
  def index?   = Inventory::WarehousePermissions::ADJUSTMENTS_VISIBLE.any? { can?(_1) }
  def show?    = index?
  def create?  = can?(:manage_inventory)
  def update?  = create?
  def destroy? = create?
  # A stock-count adjustment is reversed only by reopening its count
  # (Inventory::StockCountReopener) — voiding it alone would leave the count
  # "approved" with no stock effect.
  def void?    = create? && (!record.is_a?(StockAdjustment) || record.stock_count_id.nil?)

  class Scope < ApplicationPolicy::Scope
    def resolve = resolve_for(Inventory::WarehousePermissions::ADJUSTMENTS_VISIBLE)

    # The documents `permissions`' own warehouse scopes reach — the lookup of
    # one action (Inventory::WarehousePermissions.lookup, P2).
    def resolve_for(permissions)
      for_accessible_warehouses(scope.for_business(user.business), permissions: permissions)
    end
  end
end
