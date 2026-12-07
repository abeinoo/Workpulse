module OrganizationAccess
  # Updates a PermissionRole of the actor's business, loaded here by id (a role
  # of another business raises ActiveRecord::RecordNotFound). The actor must be
  # allowed to manage the role as it stands (PermissionRolePolicy#update?) and
  # may not add permissions or scopes beyond their own (RoleGrantCheck).
  # Inventory permission changes are audited (RoleWarehouseScopeSave); branch
  # scope changes too (RoleBranchScopes, 2026-12-06); other permission changes
  # are not (plan D1). Both are saved with the role in one transaction (RoleScopeSave).
  class UpdateRole
    Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

    # warehouse_scopes: { permission => [warehouse_id] } for the permissions
    # whose inventory scope is "selected_warehouses" (Role Edit); saved with
    # the role, in its transaction, through OrganizationAccess::RoleWarehouseScopes.
    # branch_scopes: { permission => [branch_id] } for the permissions whose
    # branch scope is "selected_branches" (Role Edit); saved likewise through
    # OrganizationAccess::RoleBranchScopes.
    def initialize(role_id, actor:, attributes:, warehouse_scopes: {}, branch_scopes: {})
      @role_id          = role_id
      @actor            = actor
      @attributes       = attributes
      @warehouse_scopes = warehouse_scopes
      @branch_scopes    = branch_scopes
    end

    def call
      role = PermissionRole.where(business_id: @actor.business_id).find(@role_id)
      return Result.new(ok: false, record: role, error: :not_authorized) unless PermissionRolePolicy.new(@actor, role).update?

      previous_permissions = role.permissions.dup
      role.assign_attributes(@attributes)
      return Result.new(ok: false, record: role, error: :invalid) if RoleGrantCheck.violations?(actor: @actor, role: role, previous_permissions: previous_permissions)
      return Result.new(ok: false, record: role, error: :invalid) unless RoleScopeSave.call(role, actor: @actor, warehouse_selections: @warehouse_scopes,
                                                                                            branch_selections: @branch_scopes)

      Result.new(ok: true, record: role)
    end
  end
end
