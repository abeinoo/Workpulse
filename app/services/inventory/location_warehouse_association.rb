module Inventory
  # The one writer of Warehouse#associated_branch_id — the optional
  # one-to-one association between a Location (Branch) and a Warehouse
  # (docs/architecture/location-warehouse-association.md). Implements the
  # Organization & Access contract OrganizationAccess::LocationWarehouse
  # (registered in config/initializers/organization_access_location_warehouse.rb)
  # and is callable directly (console, rollout task).
  #
  # Association is NOT ownership (kind "branch" + branch_id, untouched here)
  # and grants NO access: Inventory::WarehouseAccess, role scopes and reports
  # never read it. Its only consumers are the Location page and Laundry
  # consumption.
  #
  # Rules (the database enforces the same; see the migration):
  #   * a location has at most one warehouse and a warehouse at most one location;
  #   * same business only — ids are looked up inside the actor's business, so
  #     a forged id is simply not found;
  #   * only an ACTIVE operational warehouse can be newly associated (the
  #     transit warehouse never); an existing association is kept even if the
  #     warehouse was later deactivated;
  #   * a warehouse associated with another location is refused (never moved
  #     silently — unlink it there first);
  #   * an owned warehouse (kind "branch") only with its owner.
  # Authorization: BranchPolicy#update? (manage_branches) — re-checked here.
  #
  # A NEW warehouse (option "new", OrganizationAccess::LocationWarehouse::NEW)
  # is created here and only here — the one way a warehouse comes into being
  # (2026-12-03): Inventory::WarehouseManager#create_for_location, which also
  # requires WarehousePolicy#create?, then associated in the same savepoint.
  # It is central (not owned) and grants no access, like any association.
  #
  # Locks business -> branch (FOR NO KEY UPDATE, the branch lifecycle order;
  # a no-op inside CreateBranch / UpdateBranch, which hold them) -> the
  # warehouses involved (FOR UPDATE, id order). Two concurrent changes in a
  # business are serialized; the unique index is the final guard.
  # Each change is audited fail-closed (log_audit!): the column is
  # overwritten, so the audit entry is its only history.
  class LocationWarehouseAssociation
    include AuditLoggable

    Result = Struct.new(:ok, :warehouse, :previous, :code, :error, keyword_init: true) do
      def ok? = ok
      def changed? = ok && warehouse != previous
    end

    LOCK = "FOR NO KEY UPDATE".freeze

    class << self
      # --- OrganizationAccess::LocationWarehouse contract ---------------

      def current_for(branch:)
        return nil unless branch&.persisted?

        option(Warehouse.where(business_id: branch.business_id).associated_with(branch.id).first)
      end

      def options_for(branch:)
        eligible(branch).map { |warehouse| option(warehouse) }
      end

      def associate!(branch:, option_id:, actor:, new_warehouse_name: nil)
        result = new(actor: actor).call(branch_id: branch.id, warehouse_id: option_id, new_warehouse_name: new_warehouse_name)
        raise OrganizationAccess::LocationWarehouse::Failed, result.error unless result.ok?

        result
      end

      # Whether the Location form may offer "Create a new warehouse": the
      # actor may create warehouses (the location's own permission is the
      # form's). #call re-checks both.
      def creatable_by?(actor:)
        actor.present? && WarehousePolicy.new(actor, Warehouse).create?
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

      # The warehouses a location may be associated with: its current one
      # plus every active operational warehouse of its business that no other
      # location is associated with and no other location owns.
      def eligible(branch)
        own = Warehouse.where(business_id: branch.business_id).operational
        free = own.active.where(associated_branch_id: nil)
                  .where("warehouses.kind IS DISTINCT FROM 'branch' OR warehouses.branch_id = ?", branch.id || 0)
        rel = branch.persisted? ? free.or(own.associated_with(branch.id)) : free
        rel.ordered.to_a
      end

      private

      def option(warehouse)
        warehouse && OrganizationAccess::LocationWarehouse::Option.new(id: warehouse.id, name: warehouse.display_name)
      end
    end

    def initialize(actor:)
      @actor = actor
    end

    # warehouse_id blank: unlink; NEW_OPTION: create a warehouse for the
    # location (named new_warehouse_name, or the default) and associate it.
    # Returns a Result; never raises for a refusal.
    def call(branch_id:, warehouse_id:, new_warehouse_name: nil)
      target_id = warehouse_id.to_s.strip.presence
      create    = target_id == OrganizationAccess::LocationWarehouse::NEW_OPTION
      target_id = nil if create
      return failure(:warehouse_not_found) if target_id && !target_id.match?(/\A\d+\z/)

      outcome = nil
      Warehouse.transaction(requires_new: true) do
        Business.where(id: @actor.business_id).lock(LOCK).pick(:id)
        branch = Branch.where(business_id: @actor.business_id).lock(LOCK).find_by(id: branch_id)
        next outcome = failure(:location_not_found) if branch.nil?
        next outcome = failure(:not_authorized) unless BranchPolicy.new(@actor, branch).update?

        own     = Warehouse.where(business_id: branch.business_id)
        locked  = own.where(associated_branch_id: branch.id).or(own.where(id: target_id.to_i)).order(:id).lock.to_a
        current = locked.find { |w| w.associated_branch_id == branch.id }
        if create
          created = WarehouseManager.new(actor: @actor).create_for_location(location: branch, name: new_warehouse_name)
          next outcome = failure(created.code, created.error) unless created.ok?

          dissociate!(current, branch) if current
          associate!(created.warehouse, branch)
          next outcome = Result.new(ok: true, warehouse: created.warehouse, previous: current)
        end

        target  = target_id && locked.find { |w| w.id == target_id.to_i && w.operational? }
        next outcome = failure(:warehouse_not_found) if target_id && target.nil?
        next outcome = Result.new(ok: true, warehouse: current, previous: current) if target == current

        refusal = target && refusal_for(target, branch)
        next outcome = refusal if refusal

        dissociate!(current, branch) if current
        associate!(target, branch) if target
        outcome = Result.new(ok: true, warehouse: target, previous: current)
      end
      outcome
    rescue ActiveRecord::RecordNotUnique
      failure(:warehouse_taken)
    rescue ActiveRecord::RecordInvalid => e
      failure(:invalid, e.record.errors.full_messages.to_sentence)
    rescue AuditLoggable::AuditWriteFailed
      failure(:audit_failed)
    end

    private

    def refusal_for(target, branch)
      if !target.active? then failure(:warehouse_inactive, warehouse: target.name)
      elsif target.associated_branch_id.present? then failure(:warehouse_taken)
      elsif target.kind_branch? && target.branch_id != branch.id then failure(:warehouse_owned_by_other_location, warehouse: target.name)
      end
    end

    def associate!(warehouse, branch)
      warehouse.update!(associated_branch_id: branch.id)
      log_audit!(actor: @actor, auditable: warehouse, action: "associate_location",
                 changes: { associated_branch_id: [ nil, branch.id ] }, metadata: audit_metadata(warehouse, branch))
    end

    def dissociate!(warehouse, branch)
      warehouse.update!(associated_branch_id: nil)
      log_audit!(actor: @actor, auditable: warehouse, action: "dissociate_location",
                 changes: { associated_branch_id: [ branch.id, nil ] }, metadata: audit_metadata(warehouse, branch))
    end

    def audit_metadata(warehouse, branch)
      { warehouse_name: warehouse.name, warehouse_kind: warehouse.kind, location_id: branch.id, location_name: branch.name,
        location_type: branch.branch_type }
    end

    def failure(code, message = nil, **interpolation)
      message ||= I18n.t("inventory.location_warehouses.errors.#{code}", **interpolation)
      Result.new(ok: false, code: code, error: message)
    end
  end
end
