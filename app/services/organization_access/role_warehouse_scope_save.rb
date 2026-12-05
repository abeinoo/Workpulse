module OrganizationAccess
  # Saves a role together with the selected warehouses of its inventory
  # warehouse scopes (OrganizationAccess::RoleWarehouseScopes), in ONE
  # transaction: if the warehouses are refused or an audit entry cannot be
  # written, the role is not saved either. Shared by CreateRole and UpdateRole.
  # Returns true when saved; otherwise false, with the reason on role.errors.
  #
  # Audit (2026-11-28): every change to the role's INVENTORY permissions
  # (PermissionRole::INVENTORY_PERMISSIONS) is recorded in the actor's name,
  # fail-closed, in this transaction — one "inventory_permissions_update"
  # entry with the permissions granted and revoked and each warehouse scope
  # type change [before, after]. The warehouses added to / removed from a
  # Selected Warehouses list are the "warehouse_scopes_update" entry written
  # by RoleWarehouseScopes.replace! in the same transaction. A refused or
  # failed save rolls both back: no entry ever describes a change that did
  # not happen. Other permissions' changes are not audited (plan D1).
  module RoleWarehouseScopeSave
    extend AuditLoggable

    AUDIT_ACTION = "inventory_permissions_update".freeze

    module_function

    def call(role, actor:, selections:)
      created = role.new_record?
      before  = created ? { permissions: [], scopes: {} } : { permissions: Array(role.permissions_in_database),
                                                              scopes: (role.permission_scopes_in_database || {}).to_h }
      PermissionRole.transaction do
        raise ActiveRecord::Rollback unless role.save

        RoleWarehouseScopes.replace!(role: role, selections: selections, actor: actor)
        audit_inventory_permissions!(role, actor, before, created)
        true
      end || false
    rescue RoleWarehouseScopes::Refused => e
      label = e.permission ? I18n.t("admin.permission_roles.permissions.#{e.permission}", default: e.permission) : nil
      role.errors.add(:permission_scopes, I18n.t("admin.permission_roles.errors.warehouse_scope.#{e.reason}", permission: label),
                      permissions: Array(e.permission)) # the affected row, for Role Edit (message unchanged)
      false
    rescue AuditLoggable::AuditWriteFailed
      role.errors.add(:base, I18n.t("admin.permission_roles.errors.warehouse_scope.audit_failed"))
      false
    end

    # Ids and keys only — no names or personal data beyond the role's own name.
    def audit_inventory_permissions!(role, actor, before, created)
      inventory = PermissionRole::INVENTORY_PERMISSIONS
      old_perms = before[:permissions] & inventory
      new_perms = Array(role.permissions) & inventory
      scope_changes = (old_perms | new_perms).filter_map do |permission|
        old_scope = (before[:scopes][permission] if old_perms.include?(permission))
        new_scope = (role.permission_scopes.to_h[permission] if new_perms.include?(permission))
        [ permission, [ old_scope, new_scope ] ] if old_scope != new_scope && (old_scope || new_scope)
      end.to_h
      granted = new_perms - old_perms
      revoked = old_perms - new_perms
      return if granted.empty? && revoked.empty? && scope_changes.empty?

      log_audit!(actor: actor, auditable: role, action: AUDIT_ACTION,
                 changes: { "permissions" => [ old_perms.sort, new_perms.sort ], "scopes" => scope_changes },
                 metadata: { business_id: role.business_id, role_name: role.name, created: created,
                             granted: granted.sort, revoked: revoked.sort })
    end
  end
end
