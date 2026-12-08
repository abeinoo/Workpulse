# Branch scopes per role permission (2026-12-06): the branches a
# "selected_branches" scope allows for one scopable permission of one role.
# The scope VALUE itself stays in permission_roles.permission_scopes; this
# table only lists the selected branches. Owned by Organization & Access;
# written only by OrganizationAccess::RoleBranchScopes.replace!.
#
# Deliberately separate from permission_role_warehouse_scopes (Inventory &
# Purchasing): branch access and warehouse access are different authorization
# domains and never share storage.
#
# Integrity:
#   * one row per (role, permission, branch) — unique index;
#   * role, branch and the row's business_id are always the same business —
#     composite foreign keys onto (id, business_id) of permission_roles and
#     branches (no trigger needed);
#   * deleted with its role (ON DELETE CASCADE); a branch that is still
#     selected cannot be deleted (plain restrict, like every other branch
#     reference — branches are retired by deactivation anyway);
#   * a permission name is never blank.
#
# Adds a table and two unique indexes on (id, business_id) — the targets of
# the composite keys. No existing row or column changes.
class CreatePermissionRoleBranchScopes < ActiveRecord::Migration[8.1]
  def change
    add_index :branches, %i[id business_id], unique: true, name: "index_branches_on_id_and_business_id"
    add_index :permission_roles, %i[id business_id], unique: true, name: "index_permission_roles_on_id_and_business_id"

    create_table :permission_role_branch_scopes do |t|
      t.bigint :business_id, null: false
      t.bigint :permission_role_id, null: false
      t.string :permission, null: false
      t.bigint :branch_id, null: false
      t.timestamps
    end
    add_index :permission_role_branch_scopes, %i[permission_role_id permission branch_id],
              unique: true, name: "index_permission_role_branch_scopes_unique"
    add_index :permission_role_branch_scopes, :business_id
    add_index :permission_role_branch_scopes, :branch_id
    add_check_constraint :permission_role_branch_scopes, "permission <> ''",
                         name: "permission_role_branch_scopes_permission_present"

    add_foreign_key :permission_role_branch_scopes, :businesses
    add_foreign_key :permission_role_branch_scopes, :permission_roles,
                    column: %i[permission_role_id business_id], primary_key: %i[id business_id],
                    on_delete: :cascade, name: "fk_permission_role_branch_scopes_role_same_business"
    add_foreign_key :permission_role_branch_scopes, :branches,
                    column: %i[branch_id business_id], primary_key: %i[id business_id],
                    name: "fk_permission_role_branch_scopes_branch_same_business"
  end
end
