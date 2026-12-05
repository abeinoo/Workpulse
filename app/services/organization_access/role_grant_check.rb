module OrganizationAccess
  # Escalation guard shared by CreateRole and UpdateRole (formerly
  # Admin::PermissionRolesController#grants_ungrantable_permissions?).
  #
  # A non-owner may only add permissions they hold themselves, and may not grant
  # a permission at a scope broader than their own (PermissionGrants) — data
  # scopes, and inventory warehouse scopes (Branch Warehouse owner-only;
  # Selected Warehouses within their own reach per permission, I1). Runs after
  # validation so role_type defaults and normalization are included; permissions
  # the role already had are not re-checked. Adds the errors to the role and
  # returns true when the change must be refused.
  module RoleGrantCheck
    module_function

    def violations?(actor:, role:, previous_permissions:)
      role.validate
      denied    = PermissionGrants.ungrantable(actor, role.permissions - previous_permissions)
      overbroad = PermissionGrants.overbroad_scopes(actor, role)
      stock_scopes = PermissionGrants.overbroad_warehouse_scopes(actor, role)
      return false if denied.empty? && overbroad.empty? && stock_scopes.empty?

      if denied.any?
        role.errors.add(:permissions, I18n.t("admin.permission_roles.errors.cannot_grant", permissions: denied.join(", ")))
      end
      if overbroad.any?
        role.errors.add(:permission_scopes, I18n.t("admin.permission_roles.errors.scope_too_broad", permissions: overbroad.join(", ")))
      end
      stock_scopes.each do |permission, reason|
        label = I18n.t("admin.permission_roles.permissions.#{permission}", default: permission)
        role.errors.add(:permission_scopes, I18n.t("admin.permission_roles.errors.warehouse_scope.#{reason}", permission: label))
      end
      true
    end
  end
end
