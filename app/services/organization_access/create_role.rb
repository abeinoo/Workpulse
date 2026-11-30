module OrganizationAccess
  # Creates a PermissionRole in the actor's business. The role is always built
  # through actor.business; the actor must be allowed to create roles
  # (PermissionRolePolicy) and may not grant permissions or scopes beyond their
  # own (RoleGrantCheck). Inventory permission changes are audited (RoleWarehouseScopeSave);
  # other permission changes are not (plan D1).
  class CreateRole
    Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

    # warehouse_scopes: see UpdateRole.
    def initialize(actor:, attributes:, warehouse_scopes: {})
      @actor            = actor
      @attributes       = attributes
      @warehouse_scopes = warehouse_scopes
    end

    def call
      role = @actor.business.permission_roles.new(@attributes)
      return Result.new(ok: false, record: role, error: :not_authorized) unless PermissionRolePolicy.new(@actor, role).create?
      return Result.new(ok: false, record: role, error: :invalid) if RoleGrantCheck.violations?(actor: @actor, role: role, previous_permissions: [])
      return Result.new(ok: false, record: role, error: :invalid) unless RoleWarehouseScopeSave.call(role, actor: @actor, selections: @warehouse_scopes)

      Result.new(ok: true, record: role)
    end
  end
end
