module OrganizationAccess
  # Organization & Access contract for the warehouses a role's
  # "selected_warehouses" inventory scopes list (approved 2026-11-26).
  #
  # The scope VALUE is role data (PermissionRole#permission_scopes, Organization
  # & Access). The selected warehouses are Inventory & Purchasing data
  # (permission_role_warehouse_scopes), downstream of Organization & Access, so
  # the role screen and the role services go through this contract and name
  # nothing from Inventory & Purchasing. The implementation is registered at
  # boot (config/initializers/organization_access_role_warehouse_scopes.rb).
  #
  # A handler must respond to:
  #   selections_for(role:)
  #     — { permission => [warehouse_id, ...] } as stored, for the form.
  #   options_for(actor:)
  #     — the warehouses the role editor may offer: [{ id:, name:, context:,
  #       active:, grantable_for: [permission, ...] }] of the actor's business,
  #       each listing the permissions the actor may grant it for — the ones
  #       whose own warehouse scope reaches it for the actor (all of them for
  #       the owner). Plain data; context is a display label (the branch name).
  #   replace!(role:, selections:, actor:)
  #     — runs inside the caller's (role save) transaction, after the role is
  #       saved. For every permission whose configured scope is
  #       "selected_warehouses", the stored set becomes exactly the submitted
  #       ids (blank values ignored); every other row of the role is removed.
  #       Refuses — raising Refused, which must roll the caller back — an empty
  #       selection, an unknown, inactive (for a new grant), transit or other
  #       business's warehouse, any warehouse the actor cannot reach
  #       for that same permission, and — for a non-owner actor — any Branch
  #       Warehouse scope on the role. Every change is audited in the actor's
  #       name, fail-closed.
  #   overbroad_for(actor:, role:)
  #     — { permission => reason } of the role's inventory permissions whose
  #       warehouse scope is broader than the actor may grant (I1, owner
  #       decision 2026-11-28); {} for the owner. Each permission is judged on
  #       its own, against the actor's reach for THAT permission:
  #         :branch_warehouse_owner_only  a Branch Warehouse scope (it resolves
  #                                       to whatever branch the holder works at)
  #         :outside_reach                a stored Selected Warehouses list with a
  #                                       warehouse outside the actor's own reach
  #       Reads the role's scope values as they are in memory and its stored
  #       Selected Warehouses rows.
  #   retired_rows_for(role:)
  #     — [[permission, warehouse_id], ...] stored for the role's RETIRED
  #       permissions (PermissionRole::RETIRED_PERMISSIONS), for the cleanup report.
  #   remove_retired_rows!(role:)
  #     — deletes exactly those rows (inside the caller's transaction) and
  #       returns them; rows of active permissions are never touched.
  module RoleWarehouseScopes
    OPERATIONS = %i[selections_for options_for replace! overbroad_for retired_rows_for remove_retired_rows!].freeze

    class NotRegistered < StandardError; end

    # reason: :no_warehouses_selected, :invalid_warehouse, :outside_reach,
    #         :branch_warehouse_owner_only
    class Refused < StandardError
      attr_reader :reason, :permission

      def initialize(reason, permission: nil)
        @reason     = reason
        @permission = permission
        super("role warehouse scope refused: #{reason}#{" (#{permission})" if permission}")
      end
    end

    class << self
      def register(handler)
        missing = OPERATIONS.reject { |operation| handler.respond_to?(operation) }
        raise ArgumentError, "#{handler} does not implement #{missing.join(', ')}" if missing.any?

        @handler = handler
      end

      def handler
        @handler || raise(NotRegistered, "No OrganizationAccess::RoleWarehouseScopes handler is registered")
      end

      def selections_for(role:) = handler.selections_for(role: role)
      def options_for(actor:) = handler.options_for(actor: actor)
      def replace!(role:, selections:, actor:) = handler.replace!(role: role, selections: selections, actor: actor)
      def overbroad_for(actor:, role:) = handler.overbroad_for(actor: actor, role: role)
      def retired_rows_for(role:) = handler.retired_rows_for(role: role)
      def remove_retired_rows!(role:) = handler.remove_retired_rows!(role: role)
    end
  end
end
