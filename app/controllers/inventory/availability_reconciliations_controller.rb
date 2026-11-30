# Read-only reconciliation report for product availability per warehouse
# (Phase 2). Shows; never applies — Inventory::Reports::AvailabilityReconciliation
# writes nothing.
class Inventory::AvailabilityReconciliationsController < Inventory::BaseController
  def show
    authorize ProductWarehouseSetting, :reconciliation?
    @report = Inventory::Reports::AvailabilityReconciliation.new(current_user.business,
                                                                 warehouse_ids: accessible_warehouse_ids(Inventory::WarehousePermissions::PRODUCT_AVAILABILITY))
  end

  private

  # 2026-11-29: this screen's own View permission admits it; each action
  # still authorizes.
  def admitted_without_inventory_view? = policy(ProductWarehouseSetting).reconciliation?
end
