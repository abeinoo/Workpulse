module Inventory
  # Inventory & Purchasing implementation of the Organization & Access
  # contract OrganizationAccess::RoleWarehouseScopes (registered in
  # config/initializers/organization_access_role_warehouse_scopes.rb): the
  # ONLY application write path of permission_role_warehouse_scopes, i.e. the
  # warehouses a role's "selected_warehouses" inventory scope allows for each
  # permission.
  #
  # #replace! runs inside the role save transaction (OrganizationAccess::CreateRole
  # / UpdateRole), after the role row is saved, so the scope values it reads
  # are the ones being saved:
  #   * a permission whose scope is selected_warehouses gets exactly the
  #     submitted set (at least one warehouse);
  #   * every other row of the role is removed — a permission that was
  #     unchecked, moved to another scope, or retired keeps no stale selection;
  #   * a submitted id must be an operational warehouse of the role's
  #     business (never transit, never another business's); a NEW selection
  #     must also be active (an inactive one already selected may stay);
  #   * grant breadth: every newly selected warehouse must be reachable by the
  #     actor FOR THAT PERMISSION (User#inventory_warehouse_ids(permission);
  #     owners reach all) — nobody hands out warehouses they cannot use;
  #   * Branch Warehouse is owner-only (I1, 2026-11-28): a non-owner actor
  #     saving a role with any Branch Warehouse scope is refused, before
  #     anything is written — it resolves to the holder's own shift branch,
  #     which can be outside the editor's reach;
  #   * the change is audited on the role in the actor's name, fail-closed
  #     (log_audit!): if the entry cannot be written, the caller rolls back.
  # Any refusal raises OrganizationAccess::RoleWarehouseScopes::Refused.
  module RoleWarehouseScopes
    extend AuditLoggable

    Refused = OrganizationAccess::RoleWarehouseScopes::Refused
    BRANCH_WAREHOUSE = "branch_warehouse"

    module_function

    def selections_for(role:)
      return {} if role.nil? || role.new_record?
      return {} unless role.warehouse_scopes.value?("selected_warehouses") # no rows to read

      PermissionRoleWarehouseScope.where(permission_role_id: role.id, business_id: role.business_id)
                                  .order(:warehouse_id)
                                  .pluck(:permission, :warehouse_id)
                                  .group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
    end

    # Every operational warehouse of the actor's business, each with the
    # warehouse-scopable permissions the actor may grant it for: all of them
    # for the owner; otherwise the permissions whose OWN scope reaches it for
    # the actor (a scope is never borrowed across permissions).
    def options_for(actor:)
      return [] if actor&.business_id.nil?

      permissions = OrganizationAccess::PermissionCatalog.warehouse_scopable_permissions
      reach = actor.owner? ? nil : permissions.index_with { |permission| actor.inventory_warehouse_ids(permission) }
      Warehouse.where(business_id: actor.business_id).operational.includes(:branch).order(:name).filter_map do |warehouse|
        grantable = reach ? permissions.select { |permission| reach[permission]&.include?(warehouse.id) } : permissions
        next if grantable.empty?

        context = warehouse.branch&.name || I18n.t("inventory.warehouses.kinds.#{warehouse.kind || 'unclassified'}", default: "")
        { id: warehouse.id, name: warehouse.name, context: context, active: warehouse.active?, grantable_for: grantable }
      end
    end

    def replace!(role:, selections:, actor:)
      raise ArgumentError, "an actor is required" if actor.nil?
      raise ArgumentError, "the role must be saved first" unless role.persisted?
      raise ArgumentError, "the actor must belong to the role's business" if actor.business_id != role.business_id

      unless actor.owner?
        branch_scoped = role.warehouse_scopes.key(BRANCH_WAREHOUSE)
        raise Refused.new(:branch_warehouse_owner_only, permission: branch_scoped) if branch_scoped
      end

      wanted = wanted_selections(role, selections)
      # Rows exist only for a role that has, or just had, a Selected
      # Warehouses scope (or stale rows of a retired permission, removed
      # here too); any other save leaves the table untouched.
      return wanted if wanted.empty? && !had_selected_scope?(role) &&
                       !PermissionRoleWarehouseScope.where(permission_role_id: role.id).exists?

      current = PermissionRoleWarehouseScope.where(permission_role_id: role.id).lock.to_a
      changes = {}

      current.each do |row|
        next if wanted.fetch(row.permission, []).include?(row.warehouse_id)

        row.destroy!
        (changes[row.permission] ||= { added: [], removed: [] })[:removed] << row.warehouse_id
      end

      wanted.each do |permission, ids|
        existing = current.select { |row| row.permission == permission }.map(&:warehouse_id)
        added    = ids - existing
        next if added.empty?

        warehouses = Warehouse.where(business_id: role.business_id, id: added).operational.to_a
        raise Refused.new(:invalid_warehouse, permission: permission) unless warehouses.size == added.size
        raise Refused.new(:invalid_warehouse, permission: permission) unless warehouses.all?(&:active?)

        reach = actor.owner? ? nil : actor.inventory_warehouse_ids(permission)
        raise Refused.new(:outside_reach, permission: permission) if reach && (added - reach).any?

        added.each do |warehouse_id|
          PermissionRoleWarehouseScope.create!(business_id: role.business_id, permission_role_id: role.id,
                                               permission: permission, warehouse_id: warehouse_id)
        end
        (changes[permission] ||= { added: [], removed: [] })[:added].concat(added)
      end

      audit!(role, actor, changes) if changes.any?
      wanted
    end

    # I1 (owner decision 2026-11-28): the role's inventory permissions whose
    # warehouse scope the actor may not hand out, each judged on its own —
    # { permission => :branch_warehouse_owner_only | :outside_reach }.
    # Branch Warehouse: owner-only. Selected Warehouses: every stored warehouse
    # must be inside the actor's reach for that same permission (an actor who
    # does not hold the permission reaches nothing for it). The new rows of a
    # save are checked by #replace! as they are added.
    def overbroad_for(actor:, role:)
      return {} if actor.nil? || role.nil? || actor.owner?

      scopes = role.warehouse_scopes
      return {} if scopes.empty?

      stored = role.persisted? ? stored_selections(role) : {}
      scopes.each_with_object({}) do |(permission, scope), overbroad|
        if scope == BRANCH_WAREHOUSE
          overbroad[permission] = :branch_warehouse_owner_only
        elsif (ids = stored.fetch(permission, [])).any?
          reach = Array(actor.inventory_warehouse_ids(permission))
          overbroad[permission] = :outside_reach if (ids - reach).any?
        end
      end
    end

    # Selection rows stored for the role's retired permissions (cleanup report).
    def retired_rows_for(role:)
      retired_rows(role).order(:permission, :warehouse_id).pluck(:permission, :warehouse_id)
    end

    # Deletes exactly the retired permissions' rows of the role (the caller's
    # transaction, the retired-permission cleanup); returns what was removed.
    def remove_retired_rows!(role:)
      removed = retired_rows_for(role: role)
      retired_rows(role).delete_all
      removed
    end

    def retired_rows(role)
      PermissionRoleWarehouseScope.where(permission_role_id: role.id, business_id: role.business_id,
                                         permission: OrganizationAccess::PermissionCatalog.retired_permissions)
    end

    # Stored rows for every permission (whatever the in-memory scope values say).
    def stored_selections(role)
      PermissionRoleWarehouseScope.where(permission_role_id: role.id, business_id: role.business_id)
                                  .pluck(:permission, :warehouse_id)
                                  .group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
    end

    def had_selected_scope?(role)
      before = role.attribute_before_last_save(:permission_scopes) || role.permission_scopes_in_database || {}
      before.to_h.values.map(&:to_s).include?("selected_warehouses")
    end

    # { permission => [ids] } for every permission of the role whose scope is
    # selected_warehouses; refuses an empty or malformed list.
    def wanted_selections(role, selections)
      submitted = (selections || {}).to_h.transform_keys(&:to_s)
      role.warehouse_scopes.select { |_, scope| scope == "selected_warehouses" }.keys.to_h do |permission|
        raw = Array(submitted[permission]).map(&:to_s).reject(&:blank?).uniq
        raise Refused.new(:invalid_warehouse, permission: permission) unless raw.all? { _1.match?(/\A\d+\z/) }
        raise Refused.new(:no_warehouses_selected, permission: permission) if raw.empty?

        [ permission, raw.map(&:to_i).sort ]
      end
    end

    # Ids only — no names or personal data.
    def audit!(role, actor, changes)
      log_audit!(actor: actor, auditable: role, action: "warehouse_scopes_update",
                 changes: changes.transform_values { |c| [ c[:removed].sort, c[:added].sort ] },
                 metadata: { business_id: role.business_id,
                             scopes: role.warehouse_scopes.slice(*changes.keys) })
    end
  end
end
