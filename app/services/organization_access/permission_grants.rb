module OrganizationAccess
  # Privilege-escalation guard for role management (OA-S1/S3, see
  # docs/architecture/organization-access-migration-readiness.md).
  #
  # Rules — the business owner is exempt from all of them:
  #   * A user may only grant permissions they hold themselves.
  #   * A user may only manage (edit, delete, assign, un-assign) roles whose
  #     permissions they hold — no one manages a role "above" their own.
  #   * Branch scopes (2026-12-06), each judged on the actual branches it reaches
  #     against the actor's own access for that same permission: All Branches is
  #     owner-only; Current Shift Branch (it resolves to the HOLDER's branch,
  #     which can be any branch) needs the actor's own All Branches access;
  #     Selected Branches only within the actor's own branches.
  #   * Inventory warehouse scopes: Branch Warehouse is owner-only; Selected
  #     Warehouses only within the actor's own reach for that same permission.
  #   * Changing a user's role requires manage_roles, never targets the owner,
  #     and never targets the actor themselves.
  #
  # Callers resolve roles through current_user.business, so a role id from
  # another business never reaches these checks (and User validates it too).
  module PermissionGrants
    # Authority over other accounts, access and business configuration. Taking
    # control of an account (reset its password, deactivate it, change its login
    # or access) is equivalent to acquiring these, so an actor may only do it to
    # users whose administrative permissions are a subset of their own. This is a
    # deliberate minimum set; operational permissions (payroll, finance, …) are not
    # ranked here — see the "Remaining Security / Authorization Concerns" note.
    ADMINISTRATIVE_PERMISSIONS = %w[manage_roles manage_employees manage_settings manage_branches].freeze

    module_function

    def administrative_permissions(user)
      return ADMINISTRATIVE_PERMISSIONS if user.persisted? && user.owner?

      Array(user.permission_role&.permissions) & ADMINISTRATIVE_PERMISSIONS
    end

    # Privilege hierarchy: true when `actor`'s administrative authority covers
    # everything `target` holds. The owner covers everyone; nobody but the owner
    # covers the owner.
    def covers?(actor, target)
      return true if actor.owner?
      return false if target.persisted? && target.owner?

      (administrative_permissions(target) - administrative_permissions(actor)).empty?
    end

    def grantable_permissions(actor)
      return PermissionRole::ALL_PERMISSIONS if actor.owner?

      Array(actor.permission_role&.permissions)
    end

    # Permissions in `permissions` that `actor` may not grant.
    # Retired permissions grant nothing and are dropped on save, so they never
    # make a role unmanageable (PermissionRole::RETIRED_PERMISSIONS).
    def ungrantable(actor, permissions)
      return [] if actor.owner?

      Array(permissions).map(&:to_s).reject(&:blank?) - PermissionRole::RETIRED_PERMISSIONS - grantable_permissions(actor)
    end

    # ── Branch scope breadth — actual branch sets, per permission ─────────────
    # Scopable permissions in `role` whose branch scope reaches beyond what the
    # actor may hand out for that same permission (the actor's own
    # BranchAccess grant). The stored Selected Branches rows are checked here;
    # the rows a save adds are checked by RoleBranchScopes.replace! as well.
    # self, a missing, retired or unknown value grant no branch: never overbroad.
    def overbroad_scopes(actor, role)
      return [] if actor.owner? || role.nil?

      stored = role.persisted? ? RoleBranchScopes.selections_for(role: role) : {}
      (Array(role.permissions) & PermissionRole::SCOPABLE_PERMISSIONS).select do |permission|
        overbroad_branch_scope?(actor, role.scope_for(permission), permission, stored.fetch(permission, []))
      end
    end

    def overbroad_branch_scope?(actor, scope, permission, selected_ids)
      case scope
      when PermissionRole::ALL_BRANCHES         then true # owner-only
      when PermissionRole::CURRENT_SHIFT_BRANCH then !BranchAccess.all_branches?(actor, permission)
      when PermissionRole::SELECTED_BRANCHES    then !RoleBranchScopes.within_reach?(actor, permission, selected_ids)
      else false
      end
    end

    # Inventory permissions whose WAREHOUSE scope in `role` is broader than the
    # actor may grant — { permission => reason }, each permission judged
    # against the actor's own reach for that permission; Branch Warehouse is
    # owner-only (I1, owner decision 2026-11-28). Decided by Inventory &
    # Purchasing behind the RoleWarehouseScopes contract.
    def overbroad_warehouse_scopes(actor, role)
      return {} if actor.owner? || role.nil?

      RoleWarehouseScopes.overbroad_for(actor: actor, role: role)
    end

    # nil (no role) is always manageable. A role is manageable only when the
    # actor holds all of its permissions at least as broadly as the role grants
    # — branch scopes and inventory warehouse scopes alike. This is what gates
    # editing, deleting, assigning and un-assigning a role, so a non-owner can
    # never hand an employee warehouse access they could not grant themselves.
    def manageable_role?(actor, role)
      role.nil? || (ungrantable(actor, role.permissions).empty? && overbroad_scopes(actor, role).empty? &&
                    overbroad_warehouse_scopes(actor, role).empty?)
    end

    def can_change_role?(actor:, target:, from:, to:)
      return false unless actor.can?(:manage_roles)
      # persisted?: User#owner? compares owner_id with id, which is nil == nil
      # for an unsaved user in a business that has no owner yet.
      return false if target.persisted? && target.owner?
      return false if target == actor

      manageable_role?(actor, from) && manageable_role?(actor, to)
    end
  end
end
