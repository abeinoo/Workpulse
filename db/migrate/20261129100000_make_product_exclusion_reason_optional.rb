# Excluding a product from a warehouse no longer takes a reason (2026-11-29).
# Exclusion and deactivation share the Inactive row, so the database can no
# longer require status_reason on it; an Inactive row still records WHEN it
# changed. Deactivation's reason stays required in
# Inventory::ProductAvailabilityManager#deactivate.
class MakeProductExclusionReasonOptional < ActiveRecord::Migration[8.1]
  TABLE = :product_warehouse_settings

  def up
    remove_check_constraint TABLE, name: "pws_inactive_has_reason"
    add_check_constraint TABLE, "status = 'active' OR status_changed_at IS NOT NULL",
                         name: "pws_inactive_has_change_time"
  end

  def down
    if select_value("SELECT EXISTS (SELECT 1 FROM #{TABLE} WHERE status = 'inactive' AND status_reason IS NULL)")
      raise ActiveRecord::IrreversibleMigration,
            "inactive product availability rows without a reason exist; the former constraint would reject them"
    end

    remove_check_constraint TABLE, name: "pws_inactive_has_change_time"
    add_check_constraint TABLE, "status = 'active' OR (status_reason IS NOT NULL AND status_changed_at IS NOT NULL)",
                         name: "pws_inactive_has_reason"
  end
end
