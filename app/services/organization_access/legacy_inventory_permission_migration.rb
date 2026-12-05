module OrganizationAccess
  # Data step for the RETIRED inventory permissions view_inventory and
  # manage_product_availability (owner decision 2026-11-29). The application
  # no longer recognizes or honours them: they are in
  # PermissionRole::RETIRED_PERMISSIONS (never valid, dropped on every save).
  # This class only READS what saved roles still hold, to report it and —
  # with the owner's per-role approval — to grant the replacements first.
  #
  #   report(business_ids:, availability_decisions:)  read-only: per affected
  #     role, the retired keys it holds (scope value, Selected Warehouses rows),
  #     what it LOSES, what an approved grant would ADD (each replacement with
  #     a copy of the retired key's own scope — never merged, never invented),
  #     operations left without their View if nothing is granted, and what
  #     blocks a grant. Changes nothing.
  #
  #   grant!(role_ids:, availability_role_ids:)  ONLY with the owner's approval
  #     (lib/tasks/legacy_inventory_permissions.rake): for the named, unblocked
  #     roles, adds the replacements through the audited role save
  #     (RoleWarehouseScopeSave, the business owner as actor); that save also
  #     drops the retired keys (PermissionRole strips them; RoleWarehouseScopes
  #     removes their rows). Plus one "legacy_inventory_permissions_migrated" entry.
  #
  # Removing the retired keys from EVERY role — granted or not — is the
  # retired-permission cleanup (RetiredPermissionCleanup, its own approval).
  class LegacyInventoryPermissionMigration
    extend AuditLoggable

    AUDIT_ACTION = "legacy_inventory_permissions_migrated".freeze
    VIEW         = "view_inventory".freeze
    AVAILABILITY = "manage_product_availability".freeze
    KEYS         = [ VIEW, AVAILABILITY ].freeze

    # The explicit replacements of view_inventory (its former reach, one View
    # per screen; the Warehouses pages are deliberately not included).
    VIEW_REPLACEMENTS = %w[view_products view_suppliers view_goods_receipts view_purchase_requests view_stock_adjustments
                           view_stock_count_reports view_stock_transfers view_stock_valuation].freeze
    # What the retired keys gave, as the report states it.
    LOSES = {
      VIEW => [ "Products and stock levels", "Suppliers", "Purchase requests", "Goods receipts", "Stock adjustments",
                "Stock counts", "Stock transfers", "Stock value, average cost, purchasing and consumption",
                "Warehouses pages and the warehouse availability list", "Warehouse → branch supply links",
                "Dashboard low-stock section", "Entry to the Inventory module" ],
      AVAILABILITY => [ "Adding / deactivating products in warehouses and their low-stock / reorder levels",
                        "Availability Reconciliation report" ]
    }.freeze

    Mapping = Struct.new(:permission, :action, :scope, :warehouse_ids, :narrows, keyword_init: true)
    Entry = Struct.new(:business_id, :role_id, :role_name, :user_count, :legacy, :loses, :mappings, :gaps_without_grant,
                       :narrowing, :broadening, :blockers, keyword_init: true) do
      def blocked? = blockers.any?
    end
    Result = Struct.new(:ok, :applied, :skipped, :error, keyword_init: true) { def ok? = ok }

    class << self
      def report(business_ids: nil, availability_decisions: [])
        roles(business_ids).map { entry_for(_1, availability_decisions: Array(availability_decisions).map(&:to_i)) }
      end

      def grant!(role_ids:, availability_role_ids: [])
        ids = Array(role_ids).map(&:to_i)
        raise ArgumentError, "name the roles (ROLE_IDS)" if ids.empty?

        decisions = Array(availability_role_ids).map(&:to_i)
        applied, skipped = [], []
        PermissionRole.where(id: ids).order(:id).each do |role|
          entry = entry_for(role, availability_decisions: decisions)
          next skipped << entry if entry.blocked? || entry.legacy.empty?

          migrate!(role, entry) ? applied << entry : skipped << entry
        end
        Result.new(ok: true, applied: applied, skipped: skipped)
      end

      private

      def roles(business_ids)
        relation = PermissionRole.order(:business_id, :id)
        relation = relation.where(business_id: business_ids) if business_ids
        relation.select { |role| legacy_of(role).any? }
      end

      # { key => { held:, scope:, warehouse_ids: } } — read from the stored data only.
      def legacy_of(role)
        rows = RoleWarehouseScopes.retired_rows_for(role: role).group_by(&:first).transform_values { |pairs| pairs.map(&:last).sort }
        KEYS.select { |key| role.permissions.include?(key) || role.permission_scopes.to_h.key?(key) || rows.key?(key) }
            .to_h { |key| [ key, { held: role.permissions.include?(key), scope: role.permission_scopes.to_h[key].presence,
                                   warehouse_ids: rows.fetch(key, []) } ] }
      end

      def entry_for(role, availability_decisions:)
        legacy  = legacy_of(role)
        options = owner_options(role)
        stored  = RoleWarehouseScopes.selections_for(role: role)
        mappings, narrowing, broadening, blockers = [], [], [], []
        view_mappings(role, legacy[VIEW], stored, options, mappings, narrowing, blockers) if legacy.dig(VIEW, :held)
        if legacy.dig(AVAILABILITY, :held)
          availability_mappings(role, legacy[AVAILABILITY], availability_decisions, mappings, broadening, blockers)
        end

        Entry.new(business_id: role.business_id, role_id: role.id, role_name: role.name, user_count: role.users.count,
                  legacy: legacy, loses: legacy.select { _2[:held] }.keys.flat_map { LOSES.fetch(_1) },
                  mappings: mappings, gaps_without_grant: gaps(role), narrowing: narrowing, broadening: broadening,
                  blockers: blockers)
      end

      def view_mappings(role, view, stored, options, mappings, narrowing, blockers)
        scope, ids = view[:scope], view[:warehouse_ids]
        scoped = VIEW_REPLACEMENTS.reject { role.has_permission?(_1) }.select { PermissionRole.warehouse_scopable?(_1) }
        if scope.nil? && scoped.any?
          blockers << "View Inventory had no warehouse scope (it reached no warehouse): #{scoped.join(', ')} cannot copy one " \
                      "and none is invented — grant them in Role Edit with a scope you choose, or leave them out."
          return
        end
        if scope == "selected_warehouses"
          inactive = ids.reject { |id| options.dig(id, :active) }
          blockers << "View Inventory listed inactive or unknown warehouse(s) #{inactive.inspect}, which cannot be granted anew." if inactive.any?
          blockers << "View Inventory had Selected Warehouses with no warehouse listed." if ids.empty?
        end

        VIEW_REPLACEMENTS.each do |perm|
          if role.has_permission?(perm)
            own_scope, own_ids = role.scope_for(perm), Array(stored[perm]).sort
            narrows = PermissionRole.warehouse_scopable?(perm) &&
                      !(own_scope == scope && (scope != "selected_warehouses" || (ids - own_ids).empty?))
            if narrows
              narrowing << "#{perm}: already held with its own scope (#{own_scope.inspect} #{own_ids.inspect}); " \
                           "View Inventory's reach (#{scope.inspect} #{ids.inspect}) is not added to it."
            end
            mappings << Mapping.new(permission: perm, action: :keep, scope: own_scope, warehouse_ids: own_ids, narrows: narrows)
          elsif !PermissionRole.warehouse_scopable?(perm)
            mappings << Mapping.new(permission: perm, action: :add, scope: nil, warehouse_ids: [], narrows: false)
          else
            mappings << Mapping.new(permission: perm, action: :add, scope: scope,
                                    warehouse_ids: (scope == "selected_warehouses" ? ids : []), narrows: false)
          end
        end
        narrowing << "Warehouses pages: no replacement is granted (owner decision) — grant View Warehouses separately if needed."
      end

      def availability_mappings(role, availability, decisions, mappings, broadening, blockers)
        unless decisions.include?(role.id)
          blockers << "Manage Product Availability: its replacement, Manage Warehouses, also creates, edits, classifies and " \
                      "deletes warehouses — needs an explicit decision for this role (AVAILABILITY_ROLE_IDS)."
          return
        end
        scope, ids = availability[:scope], availability[:warehouse_ids]
        return blockers << "Manage Product Availability had no warehouse scope; none is invented." if scope.nil?

        %w[view_warehouses manage_warehouses].each do |perm|
          if role.has_permission?(perm)
            mappings << Mapping.new(permission: perm, action: :keep, scope: role.scope_for(perm), warehouse_ids: [], narrows: false)
          else
            mappings << Mapping.new(permission: perm, action: :add, scope: scope,
                                    warehouse_ids: (scope == "selected_warehouses" ? ids : []), narrows: false)
          end
        end
        broadening << "Manage Warehouses (approved for this role): besides product availability, it creates warehouses and " \
                      "edits, classifies and deletes those in its scope; View Warehouses opens the Warehouses pages."
      end

      # Held operations whose required View the role would lack once the
      # retired keys are gone and nothing is granted.
      def gaps(role)
        held = role.permissions - PermissionRole::RETIRED_PERMISSIONS
        held.flat_map { |perm| (PermissionRole::PERMISSION_DEPENDENCIES[perm] || []).reject { held.include?(_1) }.map { "#{perm} → #{_1}" } }
      end

      def owner_options(role)
        owner = User.find_by(id: role.business&.owner_id)
        return {} unless owner

        RoleWarehouseScopes.options_for(actor: owner).to_h { [ _1[:id], { active: _1[:active] } ] }
      end

      def migrate!(role, entry)
        owner = User.find_by(id: role.business.owner_id)
        return false unless owner

        PermissionRole.transaction do
          role.reload.lock!
          before = { permissions: role.permissions.dup, scopes: role.permission_scopes.to_h.dup }
          added  = entry.mappings.select { _1.action == :add }
          role.permissions       = (role.permissions - KEYS) | added.map(&:permission)
          role.permission_scopes = role.permission_scopes.to_h.except(*KEYS).merge(added.select(&:scope).to_h { [ _1.permission, _1.scope ] })
          selections = RoleWarehouseScopes.selections_for(role: role).except(*KEYS)
                                          .merge(added.select { _1.scope == "selected_warehouses" }.to_h { [ _1.permission, _1.warehouse_ids ] })
          raise ActiveRecord::Rollback unless RoleWarehouseScopeSave.call(role, actor: owner, selections: selections)

          # The save removed the role's stale rows (RoleWarehouseScopes.replace!), as any role save does.
          removed_rows = entry.legacy.flat_map { |key, v| v[:warehouse_ids].map { [ key, _1 ] } }
          log_audit!(actor: owner, auditable: role, action: AUDIT_ACTION,
                     changes: { "permissions" => [ before[:permissions].sort, role.permissions.sort ],
                                "scopes" => [ before[:scopes], role.permission_scopes.to_h ] },
                     metadata: { business_id: role.business_id, role_name: role.name, removed_retired_rows: removed_rows,
                                 added: added.map(&:to_h), narrowing: entry.narrowing, broadening: entry.broadening })
          true
        end || false
      end
    end
  end
end
