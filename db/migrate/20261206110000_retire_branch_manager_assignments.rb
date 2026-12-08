# Retires branch / area manager assignments (owner decision 2026-12-06).
# Branch records carry branch information only; branch-level access comes from
# Permission Role branch scopes (permission_role_branch_scopes,
# OrganizationAccess::BranchAccess). No application code reads or writes
# branches.branch_manager_id / area_manager_id any more.
#
# 1. Audit snapshot (before anything is dropped): for every branch that still
#    has a branch manager and/or an area manager, ONE audit_logs entry
#    "branch_manager_assignments_retired" on the branch, recording the last
#    assignment — ids AND the people's names at this moment (an account may be
#    renamed or deleted later) — so the information survives in the Audit Log.
#    The actor is the business owner (the business-level authority that
#    decided the retirement); a business without an owner falls back to the
#    branch manager, then the area manager (actor_id is NOT NULL).
#    Existing audit history (e.g. "branch_manager_change" entries) is untouched.
# 2. The foreign keys, indexes and both columns are dropped.
#
# Irreversible for the data: #down re-creates the empty columns, indexes and
# foreign keys only; the values are in the step-1 snapshot.
class RetireBranchManagerAssignments < ActiveRecord::Migration[8.1]
  ACTION = "branch_manager_assignments_retired".freeze

  def up
    snapshot_assignments!

    remove_foreign_key :branches, column: :branch_manager_id
    remove_foreign_key :branches, column: :area_manager_id
    remove_index :branches, name: "index_branches_on_branch_manager_id"
    remove_index :branches, name: "index_branches_on_area_manager_id"
    remove_column :branches, :branch_manager_id
    remove_column :branches, :area_manager_id
  end

  def down
    add_column :branches, :area_manager_id, :integer
    add_column :branches, :branch_manager_id, :integer
    add_index :branches, :area_manager_id, name: "index_branches_on_area_manager_id"
    add_index :branches, :branch_manager_id, name: "index_branches_on_branch_manager_id"
    add_foreign_key :branches, :users, column: :area_manager_id
    add_foreign_key :branches, :users, column: :branch_manager_id
  end

  private

  # One set-based INSERT … SELECT: no model code, so it stays correct whatever
  # the application models look like later.
  def snapshot_assignments!
    execute <<~SQL
      INSERT INTO audit_logs (actor_id, business_id, auditable_type, auditable_id, action, changes_json, metadata, created_at)
      SELECT COALESCE(businesses.owner_id, branches.branch_manager_id, branches.area_manager_id),
             branches.business_id,
             'Branch',
             branches.id,
             #{connection.quote(ACTION)},
             jsonb_build_object(
               'branch_manager_id', jsonb_build_array(branches.branch_manager_id, NULL),
               'area_manager_id',   jsonb_build_array(branches.area_manager_id, NULL)
             ),
             jsonb_build_object(
               'branch_id',           branches.id,
               'branch_name',         branches.name,
               'branch_active',       branches.active,
               'branch_manager_id',   branches.branch_manager_id,
               'branch_manager_name', NULLIF(TRIM(CONCAT_WS(' ', bm.first_name, bm.last_name)), ''),
               'area_manager_id',     branches.area_manager_id,
               'area_manager_name',   NULLIF(TRIM(CONCAT_WS(' ', am.first_name, am.last_name)), ''),
               'reason',              'Branch and area manager assignments removed; branch access now comes from Permission Role branch scopes',
               'migration',           '20261206110000'
             ),
             NOW()
      FROM branches
      JOIN businesses ON businesses.id = branches.business_id
      LEFT JOIN users bm ON bm.id = branches.branch_manager_id
      LEFT JOIN users am ON am.id = branches.area_manager_id
      WHERE branches.branch_manager_id IS NOT NULL OR branches.area_manager_id IS NOT NULL
    SQL
  end
end
