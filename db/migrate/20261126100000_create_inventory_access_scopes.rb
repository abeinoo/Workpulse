# Inventory Access Scope — WHERE an employee may use their inventory
# permissions (one scope per user). Owned by Inventory & Purchasing.
#
# RECONSTRUCTED 2026-11-26. The original file was lost from the working tree
# after it had been applied to work_pulse_development and work_pulse_test.
# This file reproduces that DDL exactly, checked against both live databases
# (columns, indexes, foreign keys and their ON DELETE rules, check
# constraint). db/schema.rb rebuilt from it hashes to the schema_sha1 stored
# in the test database. Because the version is already recorded there, it is
# a no-op on both; a database built from db/schema.rb gets the same tables.
#
# Both tables belong to a per-employee Inventory Access Scope design that was
# superseded (2026-11-26) by permission-level warehouse scopes on the role
# (permission_role_warehouse_scopes). No application code reads or writes
# them. Owner decision 2026-11-26: keep them and their data untouched; any
# cleanup is a separate, approved task.
class CreateInventoryAccessScopes < ActiveRecord::Migration[8.1]
  def change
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
  end
end
