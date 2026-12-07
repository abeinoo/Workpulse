# Branch scope test support (2026-12-06 — branch / area manager assignments
# were removed; branch access comes only from Permission Role branch scopes,
# OrganizationAccess::BranchAccess).
#
# 1. manage_branch!(user, *branches) — the replacement for the retired
#    `branch.update_column(:branch_manager_id, user.id)` fixtures: the user's
#    CURRENT role gets those branches in its Selected Branches lists, for every
#    held scopable permission whose scope is selected_branches or not set yet
#    (an unset one is set to selected_branches). Rows are role-level: every
#    holder of that role reaches them (as in the application). A user without
#    a role gets nothing (as before: managing a branch without permissions
#    granted nothing).
#
# 2. Fixture default for LEGACY specs only: a PermissionRole saved in a spec
#    with a held scopable permission whose scope is not set gets the explicit,
#    narrowest value "selected_branches" (an empty list = no branch). Together
#    with manage_branch! this reproduces the retired "unset = the branches the
#    holder manages" fixtures without granting anything more. It never applies
#    in production, and it is OFF for every spec that tests the role rules
#    themselves (tag :strict_branch_scopes, applied automatically to the paths
#    in STRICT_PATHS) — there a missing scope is refused, as in the application.
module BranchScopeHelpers
  def manage_branch!(user, *branches, permissions: nil)
    role_id = User.where(id: user.id).pick(:permission_role_id)
    return nil if role_id.nil?

    role   = PermissionRole.find(role_id)
    held   = Array(role.permissions) & PermissionRole::SCOPABLE_PERMISSIONS
    perms  = permissions ? Array(permissions).map(&:to_s) & held : held
    scopes = (role.permission_scopes || {}).to_h.dup
    perms.each { |perm| scopes[perm] = PermissionRole::SELECTED_BRANCHES if scopes[perm].blank? }
    role.update_column(:permission_scopes, scopes)

    perms.select { |perm| scopes[perm] == PermissionRole::SELECTED_BRANCHES }.each do |perm|
      branches.flatten.each do |branch|
        PermissionRoleBranchScope.find_or_create_by!(business_id: role.business_id, permission_role_id: role.id,
                                                     permission: perm, branch_id: branch.id)
      end
    end
    user.permission_role&.reload if user.association(:permission_role).loaded?
    role
  end

  # Gives `user` a role of their OWN with `template`'s permissions and scopes —
  # the replacement for fixtures where several managers shared one role and
  # each "managed" a different branch (Selected Branches are role-level).
  def own_role_copy!(user, template)
    copy = PermissionRole.create!(business_id: template.business_id, name: "#{template.name} (user #{user.id})",
                                  permissions: template.permissions, permission_scopes: template.permission_scopes,
                                  workspace: template.workspace)
    user.update_column(:permission_role_id, copy.id)
    copy
  end

  # Sets one permission's branch scope on a role (and its Selected Branches
  # list), bypassing the role services — for policy / resolver specs.
  def set_branch_scope!(role, permission, scope, branches: [])
    scopes = (role.reload.permission_scopes || {}).to_h.merge(permission.to_s => scope.to_s)
    role.update_column(:permission_scopes, scopes)
    PermissionRoleBranchScope.where(permission_role_id: role.id, permission: permission.to_s).delete_all
    Array(branches).each do |branch|
      PermissionRoleBranchScope.create!(business_id: role.business_id, permission_role_id: role.id,
                                        permission: permission.to_s, branch_id: branch.id)
    end
    role.reload
  end
end

module BranchScopeFixtureDefaults
  STRICT_PATHS = %r{
    spec/models/organization_access/
    | spec/services/organization_access/(?:branch_access|role_branch_scopes|role_scope_save|legacy_branch_scope)
    | spec/requests/admin/permission_roles
    | spec/requests/security/branch_scope
    | spec/system/permission_role
  }x

  def self.strict? = Thread.current[:strict_branch_scopes] == true

  def self.with_strict(value)
    previous = Thread.current[:strict_branch_scopes]
    Thread.current[:strict_branch_scopes] = value
    yield
  ensure
    Thread.current[:strict_branch_scopes] = previous
  end
end

PermissionRole.before_validation do
  next if BranchScopeFixtureDefaults.strict?

  held    = Array(permissions) & PermissionRole::SCOPABLE_PERMISSIONS
  missing = held.reject { |perm| (permission_scopes || {})[perm].present? }
  self.permission_scopes = (permission_scopes || {}).merge(missing.index_with { PermissionRole::SELECTED_BRANCHES }) if missing.any?
end

RSpec.configure do |config|
  config.include BranchScopeHelpers

  config.define_derived_metadata(file_path: BranchScopeFixtureDefaults::STRICT_PATHS) do |metadata|
    metadata[:strict_branch_scopes] = true unless metadata.key?(:strict_branch_scopes)
  end

  config.around(:each) do |example|
    BranchScopeFixtureDefaults.with_strict(example.metadata[:strict_branch_scopes] == true) { example.run }
  end
end
