module OrganizationAccess
  # The ONLY application write path of permission_role_branch_scopes — the
  # branches a role's "selected_branches" scope allows for each scopable
  # permission (2026-12-06). Owned by Organization & Access; deliberately
  # separate from the inventory warehouse scopes (RoleWarehouseScopes).
  #
  # #replace! runs inside the role save transaction (RoleScopeSave), after the
  # role row is saved, so the scope values it reads are the ones being saved:
  #   * a held permission whose scope is selected_branches gets exactly the
  #     submitted set — which may be empty: an empty list is NO branch, never
  #     every branch;
  #   * every other row of the role is removed — a permission that was
  #     unchecked or moved to another scope keeps no stale selection;
  #   * a submitted id must be a branch of the role's business (never another
  #     business's — also enforced by the composite foreign keys); a NEW
  #     selection must be active (an inactive one already selected may stay,
  #     so its history stays readable);
  #   * grant breadth: every newly selected branch must be inside the actor's
  #     own branch access FOR THAT PERMISSION (BranchAccess; owners reach all)
  #     — nobody hands out branches they cannot reach themselves;
  #   * the change — scope values of the role's scopable permissions and the
  #     selected branches added / removed — is audited on the role in the
  #     actor's name, fail-closed (log_audit!): if the entry cannot be written,
  #     the caller rolls back.
  # Any refusal raises Refused.
  module RoleBranchScopes
    extend AuditLoggable

    AUDIT_ACTION = "branch_scopes_update".freeze

    class Refused < StandardError
      attr_reader :reason, :permission

      def initialize(reason, permission: nil)
        @reason     = reason
        @permission = permission
        super("branch scope refused: #{reason}#{" (#{permission})" if permission}")
      end
    end

    module_function

    # { permission => [branch_id] } stored for the role.
    def selections_for(role:)
      return {} if role.nil? || role.new_record?

      PermissionRoleBranchScope.where(permission_role_id: role.id, business_id: role.business_id)
                               .order(:branch_id).pluck(:permission, :branch_id)
                               .group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
    end

    # Every branch of the actor's business, each with the scopable permissions
    # the actor may grant it for: all of them for the owner; otherwise the
    # permissions whose OWN branch access reaches it for the actor.
    def options_for(actor:)
      return [] if actor&.business_id.nil?

      permissions = PermissionRole::SCOPABLE_PERMISSIONS
      # One shift lookup and one Selected Branches query for all permissions.
      grants = actor.owner? ? nil : BranchAccess.grants(actor, permissions)
      Branch.where(business_id: actor.business_id).order(:name).filter_map do |branch|
        grantable = grants ? permissions.select { |permission| grants[permission].includes?(branch.id) } : permissions
        next if grantable.empty?

        { id: branch.id, name: branch.name, active: branch.active?, grantable_for: grantable }
      end
    end

    # before: { permissions: [...], scopes: { perm => value } } of the role as
    # it was stored before this save (empty for a new role).
    def replace!(role:, selections:, actor:, before: { permissions: [], scopes: {} }, created: false)
      raise ArgumentError, "an actor is required" if actor.nil?
      raise ArgumentError, "the role must be saved first" unless role.persisted?
      raise ArgumentError, "the actor must belong to the role's business" if actor.business_id != role.business_id

      wanted  = wanted_selections(role, selections)
      current = PermissionRoleBranchScope.where(permission_role_id: role.id).lock.to_a
      list_changes = {}

      current.each do |row|
        next if wanted.fetch(row.permission, []).include?(row.branch_id)

        row.destroy!
        (list_changes[row.permission] ||= { added: [], removed: [] })[:removed] << row.branch_id
      end

      wanted.each do |permission, ids|
        existing = current.select { |row| row.permission == permission }.map(&:branch_id)
        added    = ids - existing
        next if added.empty?

        branches = Branch.where(business_id: role.business_id, id: added).to_a
        raise Refused.new(:invalid_branch, permission: permission) unless branches.size == added.size
        raise Refused.new(:inactive_branch, permission: permission) unless branches.all?(&:active?)
        raise Refused.new(:outside_reach, permission: permission) unless within_reach?(actor, permission, added)

        added.each do |branch_id|
          PermissionRoleBranchScope.create!(business_id: role.business_id, permission_role_id: role.id,
                                            permission: permission, branch_id: branch_id)
        end
        (list_changes[permission] ||= { added: [], removed: [] })[:added].concat(added)
      end

      audit!(role, actor, before, created, list_changes)
      wanted
    end

    # The newly selected branches must be inside the actor's own access for
    # that same permission (owner / All Branches: any branch of the business).
    def within_reach?(actor, permission, branch_ids)
      return true if actor.owner?

      grant = BranchAccess.for(actor, permission)
      grant.all? || (branch_ids - grant.branch_ids).empty?
    end

    # { permission => [branch_id] } for every held permission whose scope is
    # selected_branches — exactly what was submitted (possibly empty).
    def wanted_selections(role, selections)
      submitted = (selections || {}).to_h.transform_keys(&:to_s)
      PermissionRole::SCOPABLE_PERMISSIONS.each_with_object({}) do |permission, wanted|
        next unless role.has_permission?(permission) && role.scope_for(permission) == PermissionRole::SELECTED_BRANCHES

        wanted[permission] = Array(submitted[permission]).map(&:to_s).reject(&:blank?).map(&:to_i).uniq.sort
      end
    end

    # Ids and keys only — no names or personal data beyond the role's own name.
    def audit!(role, actor, before, created, list_changes)
      scopable  = PermissionRole::SCOPABLE_PERMISSIONS
      old_held  = Array(before[:permissions]) & scopable
      new_held  = Array(role.permissions) & scopable
      old_scope = (before[:scopes] || {}).to_h
      scope_changes = (old_held | new_held).filter_map do |permission|
        was = (old_scope[permission] if old_held.include?(permission))
        now = (role.permission_scopes.to_h[permission] if new_held.include?(permission))
        [ permission, [ was, now ] ] if was != now
      end.to_h
      return if scope_changes.empty? && list_changes.empty?

      log_audit!(actor: actor, auditable: role, action: AUDIT_ACTION,
                 changes: { "scopes" => scope_changes,
                            "selected_branches" => list_changes.transform_values { |c| { "added" => c[:added].sort, "removed" => c[:removed].sort } } },
                 metadata: { business_id: role.business_id, role_name: role.name, created: created })
    end
  end
end
