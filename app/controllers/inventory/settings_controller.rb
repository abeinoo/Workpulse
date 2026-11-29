# Inventory Settings hub — a landing page for the workspace's configuration
# screens (product categories, brands, warehouse → branch supply links). Holds no settings of its own; each
# linked page keeps its own policy checks.
class Inventory::SettingsController < Inventory::BaseController
  def show
    raise Pundit::NotAuthorizedError unless policy(ProductCategory).index? || policy(Brand).index? ||
                                            policy(WarehouseBranchSupply).index?
  end

  private

  # Product catalogue viewers reach categories and brands from here (2026-11-29).
  def admitted_without_inventory_view? = policy(ProductCategory).index? || policy(Brand).index?
end
