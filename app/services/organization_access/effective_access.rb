module OrganizationAccess
  # Read-only Organization & Access interface: a user's EFFECTIVE access,
  # resolved exactly as authorization resolves it — for callers that must show
  # it (GET /api/v1/me). Never a second rule set: permissions come from
  # User#can?'s source (the owner holds every permission; otherwise the role's),
  # branch reach from BranchAccess, warehouse reach from
  # User#inventory_warehouse_ids.
  class EffectiveAccess
    def self.for(user) = new(user)

    def initialize(user)
      @user = user
    end

    # Effective permission names, sorted.
    def permissions
      @permissions ||= if @user.owner?
        PermissionRole::ALL_PERMISSIONS.sort
      else
        (Authorization.granted_permissions(@user).map(&:to_s) & PermissionRole::ALL_PERMISSIONS).sort
      end
    end

    # { id:, name: } of the user's Permission Role, or nil.
    def role
      role = @user.permission_role
      role && { id: role.id, name: role.name }
    end

    # For every held scopable permission, how far it reaches:
    #   { "type" => "branch",    "scope" => …, "branch_ids"    => [ids] | "all" }
    #   { "type" => "warehouse", "scope" => …, "warehouse_ids" => [ids] | "all" }
    # Business-level permissions have no entry. The owner's warehouse reach is
    # unrestricted (scope nil, "all").
    def scopes
      branch_scopes.merge(warehouse_scopes)
    end

    # :all when a held branch-scoped permission reaches every branch, otherwise
    # the ids any of them reach (possibly empty).
    def reachable_branch_ids
      grants = branch_grants.values
      return :all if grants.any?(&:all?)

      grants.flat_map { |grant| Array(grant.branch_ids) }.uniq.sort
    end

    def any_branch_scoped_permission? = branch_grants.any?

    private

    def branch_grants
      @branch_grants ||= begin
        held = permissions & PermissionRole::SCOPABLE_PERMISSIONS
        held.empty? ? {} : BranchAccess.grants(@user, held)
      end
    end

    def branch_scopes
      branch_grants.to_h do |permission, grant|
        [ permission.to_s, { "type" => "branch", "scope" => grant.scope,
                             "branch_ids" => grant.all? ? "all" : Array(grant.branch_ids).sort } ]
      end
    end

    def warehouse_scopes
      (permissions & PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS).to_h do |permission|
        ids   = @user.inventory_warehouse_ids(permission)
        scope = @user.owner? ? nil : @user.permission_role&.warehouse_scope_for(permission)
        [ permission, { "type" => "warehouse", "scope" => scope, "warehouse_ids" => ids.nil? ? "all" : ids } ]
      end
    end
  end
end
