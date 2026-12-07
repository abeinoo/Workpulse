module OrganizationAccess
  # Saves a role together with BOTH of its scope lists, in ONE transaction:
  #   * the inventory warehouse scopes — RoleWarehouseScopeSave, unchanged
  #     (it saves the role row and its Selected Warehouses, with its own audit);
  #   * the branch scopes — RoleBranchScopes.replace! (Selected Branches rows
  #     and the branch_scopes_update audit entry).
  # If either refuses or an audit entry cannot be written, nothing is saved —
  # neither the role nor any list. Shared by CreateRole and UpdateRole.
  # Returns true when saved; otherwise false, with the reason on role.errors.
  module RoleScopeSave
    module_function

    def call(role, actor:, warehouse_selections:, branch_selections:)
      created = role.new_record?
      before  = created ? { permissions: [], scopes: {} } : { permissions: Array(role.permissions_in_database),
                                                              scopes: (role.permission_scopes_in_database || {}).to_h }
      PermissionRole.transaction do
        raise ActiveRecord::Rollback unless RoleWarehouseScopeSave.call(role, actor: actor, selections: warehouse_selections)

        RoleBranchScopes.replace!(role: role, selections: branch_selections, actor: actor, before: before, created: created)
        true
      end || false
    rescue RoleBranchScopes::Refused => e
      label = e.permission ? I18n.t("admin.permission_roles.permissions.#{e.permission}", default: e.permission) : nil
      role.errors.add(:permission_scopes, I18n.t("admin.permission_roles.errors.branch_scope.#{e.reason}", permission: label),
                      permissions: Array(e.permission))
      false
    rescue AuditLoggable::AuditWriteFailed
      role.errors.add(:base, I18n.t("admin.permission_roles.errors.branch_scope.audit_failed"))
      false
    end
  end
end
