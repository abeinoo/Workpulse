module Inventory
  # READ-ONLY rollout plan for the optional Location ↔ Warehouse association
  # (docs/inventory/location_warehouse_rollout.md). For every location of the
  # actor's business it reports the current state and ONE proposal, never a
  # guess:
  #
  #   ALREADY_ASSOCIATED     the location has an associated warehouse — nothing to do.
  #   PROPOSED               the location OWNS exactly one active warehouse (legacy
  #                          kind "branch") that is associated with nothing: associate
  #                          it with its owner (the relationship already in force).
  #   NO_WAREHOUSE           it owns none and has none associated — stays without one
  #                          (valid). A Laundry location is REQUIRES_MANUAL_REVIEW
  #                          instead: it cannot consume material without one.
  #   REQUIRES_MANUAL_REVIEW anything else: an inactive owned warehouse, an owned
  #                          warehouse associated elsewhere (impossible by the
  #                          database rules, reported if forced), retired supply-link
  #                          candidates without ownership, an inactive location.
  #
  # Unclassified warehouses (kind NULL) and central warehouses are listed for
  # manual review with their stock and history; none is ever proposed by name.
  # Nothing is written; the only writer is #apply! (gated, separately approved).
  class LocationWarehouseAssociationPlan
    class Refused < StandardError; end

    Entry = Struct.new(:location, :owned, :associated, :proposed, :legacy_candidates, :status, :reason,
                       :on_hand, :movement_count, keyword_init: true) do
      def proposed? = status == "PROPOSED"
      def manual_review? = status == "REQUIRES_MANUAL_REVIEW"
    end
    Unattached = Struct.new(:warehouse, :on_hand, :movement_count, :legacy_location_ids, keyword_init: true)

    Outcome = Struct.new(:location_id, :status, :reason, keyword_init: true) do
      def failed? = status == "FAILED"
    end

    def initialize(actor:)
      @actor = actor
      raise Refused, I18n.t("inventory.location_warehouses.errors.not_authorized") unless authorized?
    end

    def business = @business ||= Business.find(@actor.business_id)

    def entries
      @entries ||= locations.map { |location| entry_for(location) }
    end

    # Operational warehouses no location owns or is associated with — manual review.
    def unattached
      taken = warehouses.select(&:associated_branch_id).map(&:id) + entries.filter_map { |e| e.proposed&.id }
      warehouses.reject { |w| w.kind_branch? || taken.include?(w.id) }.map do |w|
        Unattached.new(warehouse: w, on_hand: on_hand[w.id] || 0, movement_count: movement_counts[w.id] || 0,
                       legacy_location_ids: legacy_links.select { |_, wid| wid == w.id }.map(&:first))
      end
    end

    # Applies the PROPOSED association of each listed location, one transaction
    # per location, through Inventory::LocationWarehouseAssociation (locks,
    # authorization, audit). The plan is recomputed first and each entry is
    # re-checked: a location that is no longer PROPOSED is FAILED with the
    # reason, nothing is written for it, and the others continue.
    def apply!(location_ids:)
      ids = Array(location_ids).map(&:to_i).uniq
      raise Refused, "no location ids given" if ids.empty?

      ids.map do |id|
        entry = self.class.new(actor: @actor).entries.find { |e| e.location.id == id }
        next Outcome.new(location_id: id, status: "FAILED", reason: "not a location of this business") if entry.nil?
        next Outcome.new(location_id: id, status: "SKIPPED", reason: "already associated") if entry.status == "ALREADY_ASSOCIATED"
        next Outcome.new(location_id: id, status: "FAILED", reason: "not PROPOSED (#{entry.status}: #{entry.reason})") unless entry.proposed?

        result = LocationWarehouseAssociation.new(actor: @actor).call(branch_id: id, warehouse_id: entry.proposed.id)
        if result.ok?
          Outcome.new(location_id: id, status: "ASSOCIATED", reason: "#{entry.proposed.name} (##{entry.proposed.id})")
        else
          Outcome.new(location_id: id, status: "FAILED", reason: result.error)
        end
      end
    end

    private

    def authorized?
      @actor&.active? && @actor.business_id.present? && BranchPolicy.new(@actor, Branch).update?
    end

    def locations = @locations ||= business.branches.order(:id).to_a

    def warehouses = @warehouses ||= Warehouse.where(business_id: business.id).operational.order(:id).to_a

    def entry_for(location)
      owned      = warehouses.select { |w| w.kind_branch? && w.branch_id == location.id }
      associated = warehouses.find { |w| w.associated_branch_id == location.id }
      candidates = legacy_links.select { |bid, _| bid == location.id }.map(&:last).uniq
      base = { location: location, owned: owned.first, associated: associated,
               legacy_candidates: warehouses.select { |w| candidates.include?(w.id) } }

      status, reason, proposed =
        if associated then [ "ALREADY_ASSOCIATED", "associated with #{associated.name}", nil ]
        elsif owned.size > 1 then [ "REQUIRES_MANUAL_REVIEW", "owns #{owned.size} warehouses", nil ]
        elsif (own = owned.first)
          if own.associated_branch_id.present? then [ "REQUIRES_MANUAL_REVIEW", "its owned warehouse is associated with location ##{own.associated_branch_id}", nil ]
          elsif !own.active? then [ "REQUIRES_MANUAL_REVIEW", "its owned warehouse #{own.name} is inactive", nil ]
          elsif !location.active? then [ "REQUIRES_MANUAL_REVIEW", "the location is inactive (owns #{own.name})", nil ]
          else [ "PROPOSED", "associate its owned warehouse #{own.name}", own ]
          end
        elsif candidates.any? then [ "REQUIRES_MANUAL_REVIEW", "no owned warehouse; retired supply links named #{candidates.size} warehouse(s) — decide manually", nil ]
        elsif location.branch_type_laundry? then [ "REQUIRES_MANUAL_REVIEW", "Laundry location without a warehouse: consumption stays blocked until one is associated", nil ]
        else [ "NO_WAREHOUSE", "no warehouse owned or associated — valid as it is", nil ]
        end

      subject = proposed || associated || owned.first
      Entry.new(**base, status: status, reason: reason, proposed: proposed,
                        on_hand: subject ? (on_hand[subject.id] || 0) : 0,
                        movement_count: subject ? (movement_counts[subject.id] || 0) : 0)
    end

    def on_hand
      @on_hand ||= InventoryMovement.where(business_id: business.id).group(:warehouse_id).sum(Arel.sql(StockLevels::SIGNED))
    end

    def movement_counts
      @movement_counts ||= InventoryMovement.where(business_id: business.id).group(:warehouse_id).count
    end

    # [[branch_id, warehouse_id], …] from the retired supply links (history
    # table, no model) — a hint for manual review only, never a proposal.
    def legacy_links
      @legacy_links ||= begin
        table = Arel::Table.new(:warehouse_branch_supplies)
        ids   = warehouses.map(&:id)
        ids.empty? ? [] : ActiveRecord::Base.connection.select_rows(
          table.project(table[:branch_id], table[:warehouse_id]).where(table[:warehouse_id].in(ids)).to_sql
        ).map { |b, w| [ b.to_i, w.to_i ] }
      end
    end
  end
end
