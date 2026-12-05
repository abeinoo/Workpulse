module Inventory
  # The ONE writer of Warehouse#associated_branch_id — a warehouse's Location
  # (docs/architecture/location-warehouse-association.md,
  # docs/architecture/warehouse-location-canonical-link.md). Implements the
  # Organization & Access contract OrganizationAccess::LocationWarehouse
  # (registered in config/initializers/organization_access_location_warehouse.rb).
  #
  # The association is IMMUTABLE once set (decision R-e): there is no unlink,
  # move or replace path. It is written in exactly two ways:
  #   #create_for — a NEW warehouse for a Location that has none, inserted
  #                 with associated_branch_id already set (the Location form);
  #   #call       — an existing, UNLINKED warehouse linked to a Location that
  #                 has none: the one-time legacy link, used only by the P0
  #                 explicit-pairs rollout (Inventory::LocationWarehousePairRollout).
  # A Location that already has a warehouse refuses both; a blank choice never
  # unlinks. Association is NOT ownership (kind "branch" + branch_id, never
  # touched here) and grants NO access.
  #
  # Rules (the database enforces the same where it can; see the migration):
  #   * a Location has at most one warehouse and a warehouse at most one Location;
  #   * same business only — ids are looked up inside the actor's business;
  #   * only an ACTIVE operational warehouse can be linked (never transit);
  #   * an owned warehouse (kind "branch") only with its owner;
  #   * a Location that still OWNS an unlinked legacy warehouse gets no new
  #     warehouse — that one must be linked first (P0), or it would be left
  #     without a Location for good.
  # Authorization, re-checked here: BranchPolicy#update? (manage_branches) for
  # both paths, plus WarehousePolicy#create? to create a warehouse.
  #
  # Locks business -> Location (FOR NO KEY UPDATE, the location lifecycle
  # order; a no-op inside CreateBranch / UpdateBranch, which hold them) -> the
  # warehouses involved (FOR UPDATE, id order). Concurrent attempts on one
  # Location are serialized; the unique index is the final guard. Every write
  # is audited fail-closed (log_audit!), in the same savepoint.
  class LocationWarehouseAssociation
    include AuditLoggable

    Result = Struct.new(:ok, :warehouse, :previous, :code, :error, keyword_init: true) do
      def ok? = ok
      def changed? = ok && warehouse != previous
    end

    LOCK = "FOR NO KEY UPDATE".freeze
    CREATE_SOURCE = "location".freeze

    class << self
      # --- OrganizationAccess::LocationWarehouse contract ---------------

      def current_for(branch:)
        return nil unless branch&.persisted?

        option(Warehouse.where(business_id: branch.business_id).associated_with(branch.id).first)
      end

      # The Location form's choice: blank or KEEP leaves everything as it is
      # (never unlinks); NEW_OPTION creates a warehouse for the Location; a
      # warehouse id is refused — an existing warehouse is never chosen on the
      # form (R-e). Raises Failed with the translated refusal.
      def associate!(branch:, option_id:, actor:, new_warehouse_name: nil)
        choice = option_id.to_s.strip
        return Result.new(ok: true) if choice.empty?

        unless choice == OrganizationAccess::LocationWarehouse::NEW_OPTION
          raise OrganizationAccess::LocationWarehouse::Failed, I18n.t("inventory.location_warehouses.errors.association_immutable")
        end

        result = new(actor: actor).create_for(branch_id: branch.id, name: new_warehouse_name)
        raise OrganizationAccess::LocationWarehouse::Failed, result.error unless result.ok?

        result
      end

      # Whether the Location form may offer "Create a new warehouse" for this
      # actor (a warehouse-creation permission; the Location's own permission
      # is the form's). #create_for re-checks everything under the locks.
      def creatable_by?(actor:)
        actor.present? && WarehousePolicy.new(actor, Warehouse).create?
      end

      # Why the Location cannot get a new warehouse right now, or nil: it
      # already has one, or it still owns an unlinked legacy warehouse.
      def creation_blocker_for(branch:)
        return nil unless branch&.persisted?

        own = Warehouse.where(business_id: branch.business_id)
        if (linked = own.associated_with(branch.id).first)
          I18n.t("inventory.location_warehouses.errors.location_has_warehouse", warehouse: linked.name)
        elsif (legacy = own.find_by(kind: "branch", branch_id: branch.id, associated_branch_id: nil))
          I18n.t("inventory.location_warehouses.errors.location_owns_unlinked_warehouse", warehouse: legacy.name)
        end
      end

      def blocker_for(branch:)
        own = Warehouse.where(business_id: branch.business_id)
        if (owned = own.find_by(kind: "branch", branch_id: branch.id))
          I18n.t("inventory.location_warehouses.errors.location_owns_warehouse", warehouse: owned.name)
        elsif (linked = own.associated_with(branch.id).first)
          I18n.t("inventory.location_warehouses.errors.location_has_associated_warehouse", warehouse: linked.name)
        end
      end

      # -----------------------------------------------------------------

      private

      def option(warehouse)
        warehouse && OrganizationAccess::LocationWarehouse::Option.new(id: warehouse.id, name: warehouse.display_name)
      end
    end

    def initialize(actor:)
      @actor = actor
    end

    # Creates a NEW warehouse for the Location and links it in the same
    # statement (central, active, unowned; default name "<Location> –
    # المخزن"). Refused — nothing written — when the Location already has a
    # warehouse or still owns an unlinked legacy one, or the actor may not
    # manage the Location or create warehouses. Returns a Result.
    def create_for(branch_id:, name: nil, description: nil)
      outcome = nil
      Warehouse.transaction(requires_new: true) do
        branch = lock_location(branch_id)
        next outcome = failure(:location_not_found) if branch.nil?
        next outcome = failure(:not_authorized) unless BranchPolicy.new(@actor, branch).update?

        own = Warehouse.where(business_id: branch.business_id)
        if (current = own.associated_with(branch.id).lock.first)
          next outcome = failure(:location_has_warehouse, warehouse: current.name)
        end
        if (legacy = own.where(kind: "branch", branch_id: branch.id, associated_branch_id: nil).lock.first)
          next outcome = failure(:location_owns_unlinked_warehouse, warehouse: legacy.name)
        end

        built = WarehouseManager.new(actor: @actor).build_for_location(location: branch, name: name, description: description)
        next outcome = failure(built.code, built.error) unless built.ok?

        warehouse = built.warehouse
        warehouse.associated_branch_id = branch.id
        warehouse.save!
        log_audit!(actor: @actor, auditable: warehouse, action: "create",
                   changes: { name: [ nil, warehouse.name ], kind: [ nil, warehouse.kind ], branch_id: [ nil, nil ],
                              status: [ nil, warehouse.status ], associated_branch_id: [ nil, branch.id ] },
                   metadata: { business_id: warehouse.business_id, kind: warehouse.kind, branch_id: nil,
                               source: CREATE_SOURCE, location_id: branch.id, location_name: branch.name })
        log_audit!(actor: @actor, auditable: warehouse, action: "associate_location",
                   changes: { associated_branch_id: [ nil, branch.id ] },
                   metadata: audit_metadata(warehouse, branch, source: CREATE_SOURCE))
        outcome = Result.new(ok: true, warehouse: warehouse, previous: nil)
      end
      outcome
    rescue ActiveRecord::RecordNotUnique
      failure(:location_has_warehouse, warehouse: "—")
    rescue ActiveRecord::RecordInvalid => e
      invalid(e.record)
    rescue AuditLoggable::AuditWriteFailed
      failure(:audit_failed)
    end

    # Links an existing, UNLINKED warehouse to a Location that has none — the
    # one-time legacy link (P0 rollout). Idempotent for the pair that is
    # already linked; never unlinks (blank is refused), never replaces or
    # moves. source: tag recorded in the audit metadata. Returns a Result.
    def call(branch_id:, warehouse_id:, source: nil)
      target_id = warehouse_id.to_s.strip.presence
      return failure(:association_immutable) if target_id.nil?
      return failure(:warehouse_not_found) unless target_id.match?(/\A\d+\z/)

      outcome = nil
      Warehouse.transaction(requires_new: true) do
        branch = lock_location(branch_id)
        next outcome = failure(:location_not_found) if branch.nil?
        next outcome = failure(:not_authorized) unless BranchPolicy.new(@actor, branch).update?

        own     = Warehouse.where(business_id: branch.business_id)
        locked  = own.where(associated_branch_id: branch.id).or(own.where(id: target_id.to_i)).order(:id).lock.to_a
        current = locked.find { |w| w.associated_branch_id == branch.id }
        target  = locked.find { |w| w.id == target_id.to_i && w.operational? }
        next outcome = failure(:warehouse_not_found) if target.nil?
        next outcome = Result.new(ok: true, warehouse: current, previous: current) if target == current
        next outcome = failure(:location_has_warehouse, warehouse: current.name) if current

        refusal = refusal_for(target, branch)
        next outcome = refusal if refusal

        target.update!(associated_branch_id: branch.id)
        log_audit!(actor: @actor, auditable: target, action: "associate_location",
                   changes: { associated_branch_id: [ nil, branch.id ] }, metadata: audit_metadata(target, branch, source: source))
        outcome = Result.new(ok: true, warehouse: target, previous: nil)
      end
      outcome
    rescue ActiveRecord::RecordNotUnique
      failure(:warehouse_taken)
    rescue ActiveRecord::RecordInvalid => e
      invalid(e.record)
    rescue AuditLoggable::AuditWriteFailed
      failure(:audit_failed)
    end

    private

    # Business, then the Location (FOR NO KEY UPDATE) — the location
    # lifecycle order. nil when the Location is not of the actor's business.
    def lock_location(branch_id)
      Business.where(id: @actor.business_id).lock(LOCK).pick(:id)
      Branch.where(business_id: @actor.business_id).lock(LOCK).find_by(id: branch_id)
    end

    def refusal_for(target, branch)
      if !target.active? then failure(:warehouse_inactive, warehouse: target.name)
      elsif target.associated_branch_id.present? then failure(:warehouse_taken)
      elsif target.kind_branch? && target.branch_id != branch.id then failure(:warehouse_owned_by_other_location, warehouse: target.name)
      end
    end

    def audit_metadata(warehouse, branch, source:)
      { warehouse_name: warehouse.name, warehouse_kind: warehouse.kind, location_id: branch.id, location_name: branch.name,
        location_type: branch.branch_type, source: source }.compact
    end

    def invalid(record)
      if record.errors.of_kind?(:name, :taken)
        Result.new(ok: false, code: :name_taken, error: I18n.t("inventory.warehouses.errors.name_taken", name: record.name))
      else
        failure(:invalid, record.errors.full_messages.to_sentence)
      end
    end

    def failure(code, message = nil, **interpolation)
      message ||= I18n.t("inventory.location_warehouses.errors.#{code}", **interpolation)
      Result.new(ok: false, code: code, error: message)
    end
  end
end
