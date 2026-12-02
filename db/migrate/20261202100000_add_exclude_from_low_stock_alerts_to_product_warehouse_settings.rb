# Per-warehouse low-stock alert exclusion (2026-12-02).
#
# A low-stock threshold of 0 no longer means "no alert": an Active pair with
# threshold 0 alerts once its stock is at 0 (or below). Leaving a pair out of
# low-stock alerts is now this explicit flag. It is independent of the
# threshold, of the pair's warehouse exclusion (status), of the warehouse's
# availability and of inventory tracking.
#
# NOT NULL, default false: every existing row stays included.
class AddExcludeFromLowStockAlertsToProductWarehouseSettings < ActiveRecord::Migration[8.1]
  def change
    add_column :product_warehouse_settings, :exclude_from_low_stock_alerts, :boolean, default: false, null: false
  end
end
