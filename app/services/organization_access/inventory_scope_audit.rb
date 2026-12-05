module OrganizationAccess
  # READ-ONLY deployment audit of the inventory warehouse scopes on saved roles
  # (the per-permission scope redesign, 2026-11-26/27). Since then a
  # warehouse-scopable inventory permission reaches ONLY what its own explicit
  # scope on the role allows (User#inventory_warehouse_ids): there is no
  # fallback and no "every warehouse" answer for anyone but the owner. A held
  # permission without a valid scope therefore reaches NO warehouse — after a
  # deployment, its holders silently lose that access. This audit lists, per
  # role, what each such permission will reach, so an operator can decide
  # BEFORE deploying. It assigns nothing and changes nothing: every gap is a
  # decision for the business (which warehouses?), never a default.
  #
  #   report(business_ids: nil)  pure reads; returns one Entry per role holding
  #     at least one warehouse-scopable permission (retired keys ignored — see
  #     RetiredPermissionCleanup.report for those).
  #   read_only_report(...)      the same inside a READ ONLY database
  #     transaction that is always rolled back (any write raises), refused
  #     inside an open transaction — what the rake task uses:
  #       bin/rails organization_access:inventory_scopes:report [BUSINESS_IDS=1,2]
  #
  # Per permission (Finding#status):
  #   ok_branch        Branch Warehouse — resolved per user and per business day
  #                    from today's shift (users_unresolved: holders it gives
  #                    no warehouse today)
  #   ok_selected      Selected Warehouses with at least one active warehouse
  #   missing          no scope value             -> reaches nothing
  #   invalid          a value that is not a warehouse scope -> reaches nothing
  #   selected_empty   Selected Warehouses, no warehouse listed -> nothing
  #   selected_inactive Selected Warehouses listing only inactive warehouses
  #                    -> nothing usable
  # A role is `needs_decision` when any permission reaches nothing; `warnings`
  # collects what is usable but worth a look (inactive warehouses in a list,
  # holders unresolved today, the role failing validation).
  class InventoryScopeAudit
    VALID_SCOPES = PermissionRole::WAREHOUSE_SCOPE_OPTIONS
    NO_REACH = %i[missing invalid selected_empty selected_inactive].freeze

    Finding = Struct.new(:permission, :scope, :status, :warehouse_ids, :inactive_ids, :users_unresolved, keyword_init: true) do
      def reaches_nothing? = NO_REACH.include?(status)
    end
    Entry = Struct.new(:business_id, :role_id, :role_name, :user_count, :valid, :findings, :warnings, keyword_init: true) do
      def needs_decision? = findings.any?(&:reaches_nothing?)
      def gaps = findings.select(&:reaches_nothing?)
    end

    class << self
      def report(business_ids: nil)
        relation = PermissionRole.order(:business_id, :id)
        relation = relation.where(business_id: business_ids) if business_ids
        active_by_business = {}
        relation.filter_map do |role|
          # An OPTIONAL scope left unset is not a gap (the permission works
          # business-wide without one), so it is not reported.
          scopable = (role.permissions - PermissionRole::RETIRED_PERMISSIONS).select { PermissionRole.warehouse_scopable?(_1) }
                                                                             .reject { optional_unset?(role, _1) }
          next if scopable.empty?

          active = (active_by_business[role.business_id] ||= active_warehouse_ids(role.business))
          entry_for(role, scopable, active)
        end
      end

      def read_only_report(business_ids: nil)
        connection = PermissionRole.connection
        raise ArgumentError, "run the inventory scope audit outside any open transaction" if connection.transaction_open?

        entries = nil
        connection.transaction do
          connection.execute("SET TRANSACTION READ ONLY")
          entries = report(business_ids: business_ids)
          raise ActiveRecord::Rollback
        end
        entries
      end

      private

      def optional_unset?(role, permission)
        PermissionRole.optional_warehouse_scope?(permission) && role.permission_scopes.to_h[permission].blank?
      end

      def entry_for(role, scopable, active)
        selections = RoleWarehouseScopes.selections_for(role: role)
        users      = role.users.to_a
        findings   = scopable.map { |permission| finding_for(role, permission, selections, active, users) }
        warnings   = []
        warnings << "the role does not pass validation (#{role.errors.full_messages.to_sentence}) — it cannot be saved until fixed" unless role.valid?
        findings.select { _1.inactive_ids.any? && !_1.reaches_nothing? }.each do |f|
          warnings << "#{f.permission}: lists inactive warehouse(s) #{f.inactive_ids.inspect}"
        end
        findings.select { _1.users_unresolved.to_i.positive? }.each do |f|
          warnings << "#{f.permission}: #{f.users_unresolved} holder(s) have no branch warehouse today (no applicable shift, or a branch without one)"
        end
        Entry.new(business_id: role.business_id, role_id: role.id, role_name: role.name, user_count: users.size,
                  valid: role.errors.empty?, findings: findings, warnings: warnings)
      end

      def finding_for(role, permission, selections, active, users)
        scope = role.permission_scopes.to_h[permission].presence
        base  = { permission: permission, scope: scope, warehouse_ids: [], inactive_ids: [], users_unresolved: 0 }
        return Finding.new(**base, status: :missing) if scope.nil?
        return Finding.new(**base, status: :invalid) unless VALID_SCOPES.include?(scope)

        if scope == "branch_warehouse"
          unresolved = users.count { |user| user.active? && user.inventory_warehouse_ids(permission).empty? }
          return Finding.new(**base, status: :ok_branch, users_unresolved: unresolved)
        end

        ids      = Array(selections[permission]).sort
        inactive = ids - active
        status   = if ids.empty? then :selected_empty
        elsif (ids - inactive).empty? then :selected_inactive
        else :ok_selected
        end
        Finding.new(**base, status: status, warehouse_ids: ids, inactive_ids: inactive)
      end

      # The business's operational warehouses that are active, through the
      # Organization & Access contract (the owner's options: every one of them).
      def active_warehouse_ids(business)
        owner = User.find_by(id: business&.owner_id)
        return [] unless owner

        RoleWarehouseScopes.options_for(actor: owner).select { _1[:active] }.map { _1[:id] }
      end
    end
  end
end
