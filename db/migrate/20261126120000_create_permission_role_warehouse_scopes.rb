# Inventory warehouse scopes per role permission (approved 2026-11-26): the
# warehouses a "selected_warehouses" scope allows for one inventory
# permission of one role. The scope VALUE itself stays in
# permission_roles.permission_scopes (no change there); this table only lists
# the selected warehouses. Owned by Inventory & Purchasing; written only by
# Inventory::RoleWarehouseScopes through the Organization & Access contract
# OrganizationAccess::RoleWarehouseScopes.
#
# Integrity:
#   * one row per (role, permission, warehouse) — unique index;
#   * deleted with its role (ON DELETE CASCADE); a warehouse that is still
#     selected cannot be deleted (plain foreign key, like every other
#     warehouse reference);
#   * never the system transit warehouse — the existing
#     reject_transit_warehouse_reference() guard, as on warehouse_assignments;
#   * role, warehouse and the row's business_id are always the same business —
#     permission_role_warehouse_scopes_same_business() trigger;
#   * a permission name is never blank.
#
# Adds a table only: no existing row, column or trigger changes.
class CreatePermissionRoleWarehouseScopes < ActiveRecord::Migration[8.1]
  def up
    create_table :permission_role_warehouse_scopes do |t|
      t.references :business, null: false, foreign_key: true
      t.references :permission_role, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :permission, null: false
      t.references :warehouse, null: false, foreign_key: true
      t.timestamps
    end
    add_index :permission_role_warehouse_scopes, %i[permission_role_id permission warehouse_id],
              unique: true, name: "index_permission_role_warehouse_scopes_unique"
    add_check_constraint :permission_role_warehouse_scopes, "permission <> ''",
                         name: "permission_role_warehouse_scopes_permission_present"

    execute <<~SQL
      CREATE TRIGGER permission_role_warehouse_scopes_operational_warehouse_only
      BEFORE INSERT OR UPDATE OF warehouse_id ON permission_role_warehouse_scopes
      FOR EACH ROW EXECUTE FUNCTION public.reject_transit_warehouse_reference('warehouse_id');
    SQL

    execute <<~SQL
      CREATE FUNCTION public.permission_role_warehouse_scopes_same_business() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        IF NOT EXISTS (SELECT 1 FROM permission_roles WHERE id = NEW.permission_role_id AND business_id = NEW.business_id)
           OR NOT EXISTS (SELECT 1 FROM warehouses WHERE id = NEW.warehouse_id AND business_id = NEW.business_id) THEN
          RAISE EXCEPTION 'permission_role_warehouse_scopes: role, warehouse and business must be the same business'
            USING ERRCODE = 'check_violation';
        END IF;
        RETURN NEW;
      END;
      $$;
    SQL
    execute <<~SQL
      CREATE TRIGGER permission_role_warehouse_scopes_same_business
      BEFORE INSERT OR UPDATE ON permission_role_warehouse_scopes
      FOR EACH ROW EXECUTE FUNCTION public.permission_role_warehouse_scopes_same_business();
    SQL
  end

  def down
    drop_table :permission_role_warehouse_scopes # drops both triggers with it
    execute "DROP FUNCTION IF EXISTS public.permission_role_warehouse_scopes_same_business();"
  end
end
