module OrganizationAccess
  # Creates a PermissionRole in the actor's business. The role is always built
  # through actor.business; the actor must be allowed to create roles
  # (PermissionRolePolicy) and may not grant permissions or scopes beyond their
  # own (RoleGrantCheck). Inventory permission changes are audited
  # (RoleWarehouseScopeSave); branch scope changes too (RoleBranchScopes,
  # 2026-12-06); other permission changes are not (plan D1). Both are saved with
  # the role in one transaction (RoleScopeSave).
  class CreateRole
    Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

    # warehouse_scopes / branch_scopes: see UpdateRole.
    def initialize(actor:, attributes:, warehouse_scopes: {}, branch_scopes: {})
      @actor            = actor
      @attributes       = attributes
      @warehouse_scopes = warehouse_scopes
      @branch_scopes    = branch_scopes
    end

    def call
      role = @actor.business.permission_roles.new(@attributes)
      return Result.new(ok: false, record: role, error: :not_authorized) unless PermissionRolePolicy.new(@actor, role).create?
      return Result.new(ok: false, record: role, error: :invalid) if RoleGrantCheck.violations?(actor: @actor, role: role, previous_permissions: [])
      return Result.new(ok: false, record: role, error: :invalid) unless RoleScopeSave.call(role, actor: @actor, warehouse_selections: @warehouse_scopes,
                                                                                            branch_selections: @branch_scopes)

      Result.new(ok: true, record: role)
    end
  end
end
