# Retires the employee-level inventory warehouse access system (approved
# 2026-11-27). Inventory warehouse access now comes ONLY from the explicit
# warehouse scopes of a role's inventory permissions
# (permission_roles.permission_scopes + permission_role_warehouse_scopes).
#
# PREPARED, NOT APPLIED: kept outside db/migrate until the owner approves
# applying it (an unapplied file in db/migrate blocks every page in
# development and every spec run). Take a database backup first: the dropped
# rows cannot be brought back by `down`.
#
#   1. Drops warehouse_assignments — the per-employee warehouse list (its
#      foreign keys, indexes and transit-guard trigger go with it). Its history
#      stays in audit_logs (auditable_type "WarehouseAssignment").
#   2. Drops inventory_access_scopes and inventory_access_scope_branches — the
#      superseded per-employee scope tables (no code reads or writes them).
#   3. Removes the retired permissions access_all_warehouses and
#      manage_warehouse_access from every role (and any scope stored for them),
#      and any "all_warehouses" warehouse scope value — otherwise those roles
#      would fail validation and could no longer be saved. No other permission,
#      scope or role column is touched.
#
# Not touched: businesses.settings keeps any stored
# "warehouse_access_fail_closed" key (JSON data, read by nothing any more);
# every employee, warehouse, stock, document and audit row.
class RetireEmployeeWarehouseAccess < ActiveRecord::Migration[8.1]
  RETIRED_PERMISSIONS = %w[access_all_warehouses manage_warehouse_access].freeze

  def up
    drop_table :warehouse_assignments # trigger, indexes and foreign keys go with it
    drop_table :inventory_access_scope_branches
    drop_table :inventory_access_scopes

    retired = RETIRED_PERMISSIONS.map { |p| connection.quote(p) }.join(", ")
    execute <<~SQL
      UPDATE permission_roles
      SET permissions = COALESCE((SELECT jsonb_agg(p) FROM jsonb_array_elements(permissions) AS p
                                  WHERE p #>> '{}' NOT IN (#{retired})), '[]'::jsonb),
          updated_at = now()
      WHERE permissions ?| ARRAY[#{retired}]
    SQL
    execute <<~SQL
      UPDATE permission_roles
      SET permission_scopes = (SELECT COALESCE(jsonb_object_agg(key, value), '{}'::jsonb)
                               FROM jsonb_each(permission_scopes)
                               WHERE key NOT IN (#{retired}) AND value #>> '{}' <> 'all_warehouses'),
          updated_at = now()
      WHERE permission_scopes ?| ARRAY[#{retired}]
         OR EXISTS (SELECT 1 FROM jsonb_each(permission_scopes) WHERE value #>> '{}' = 'all_warehouses')
    SQL
  end

  # Recreates the structures only (empty); the dropped rows and the removed
  # permissions are not restored — restore the pre-migration backup for those.
  def down
    create_table :inventory_access_scopes do |t|
      t.references :business, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.string :scope_type, null: false
      t.timestamps
    end
    add_check_constraint :inventory_access_scopes,
                         "scope_type IN ('current_shift_branch', 'assigned_branches', 'selected_warehouses', 'all_sales_branches')",
                         name: "inventory_access_scopes_scope_type_valid"
    create_table :inventory_access_scope_branches do |t|
      t.references :inventory_access_scope, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :branch, null: false, foreign_key: true
      t.timestamps
    end
    add_index :inventory_access_scope_branches, %i[inventory_access_scope_id branch_id],
              unique: true, name: "index_inventory_access_scope_branches_unique"

    create_table :warehouse_assignments do |t|
      t.references :user, null: false, foreign_key: true
      t.references :warehouse, null: false, foreign_key: true
      t.timestamps
    end
    add_index :warehouse_assignments, %i[user_id warehouse_id], unique: true
    execute <<~SQL
      CREATE TRIGGER warehouse_assignments_operational_warehouse_only
      BEFORE INSERT OR UPDATE OF warehouse_id ON warehouse_assignments
      FOR EACH ROW EXECUTE FUNCTION public.reject_transit_warehouse_reference('warehouse_id');
    SQL
  end
end
