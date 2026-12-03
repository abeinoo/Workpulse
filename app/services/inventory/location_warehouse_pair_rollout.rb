module Inventory
  # P0 of the canonical Location link (docs/architecture/warehouse-location-canonical-link.md):
  # links legacy warehouses to Locations from EXPLICIT pairs only — every
  # "location:warehouse" pair is typed by a person and approved separately
  # (decision Q3). Nothing is inferred: not from names, not from ownership.
  # The read-only plan (Inventory::LocationWarehouseAssociationPlan) is only a
  # cross-check — a pair that is not the plan's own PROPOSED pair is refused
  # unless it is also listed in manual_pairs (separately approved).
  #
  #   rollout = Inventory::LocationWarehousePairRollout.new(
  #     actor: user, pairs: "3:2,4:3,5:4", approved_business_ids: "2")
  #   rollout.review    # read-only: one Line per pair
  #   rollout.execute!  # writes — only when every pair passed #review
  #
  # Review statuses: WOULD_ASSOCIATE, ALREADY_ASSOCIATED (exactly this pair is
  # already linked — idempotent, nothing to write), REFUSED (with the reason).
  # Execute statuses: ASSOCIATED, ALREADY_ASSOCIATED, FAILED.
  #
  # Refused (InputError, before anything is read or written): no pairs, a
  # malformed pair, a Location or a Warehouse named twice, manual pairs that
  # are not among the pairs, an actor's business not in approved_business_ids.
  # Refused per pair: a Location or Warehouse not found in the actor's
  # business (another business's ids are simply not found), the transit
  # warehouse, an inactive warehouse, a warehouse owned by another Location, a
  # warehouse already linked to another Location, a Location already linked to
  # another warehouse (an association is never overwritten), a pair that
  # differs from the plan without manual approval.
  #
  # #execute! re-checks each pair under the business -> Location -> warehouse
  # locks (the association service's order), then links it through
  # Inventory::LocationWarehouseAssociation (authorization, fail-closed audit
  # "associate_location", source "rollout_pairs"). One transaction per pair.
  # Only warehouses.associated_branch_id is written — never kind, branch_id
  # (ownership), status, stock, movements or documents. Never run by a
  # migration, deploy or job: only by the rake task.
  class LocationWarehousePairRollout
    class InputError < StandardError; end

    PAIR = /\A(\d+):(\d+)\z/
    LOCK = LocationWarehouseAssociation::LOCK
    AUDIT_SOURCE = "rollout_pairs".freeze

    Pair = Struct.new(:location_id, :warehouse_id, keyword_init: true) do
      def to_s = "#{location_id}:#{warehouse_id}"
    end
    Line = Struct.new(:pair, :status, :reason, :manual, :location_name, :warehouse_name, keyword_init: true) do
      def refused? = status == "REFUSED"
      def failed?  = status == "FAILED"
    end

    attr_reader :pairs, :manual_pairs

    def initialize(actor:, pairs:, approved_business_ids:, manual_pairs: nil)
      @actor        = actor
      @pairs        = parse(pairs, required: true)
      @manual_pairs = parse(manual_pairs, required: false)
      check_input!(approved_business_ids)
      @plan = LocationWarehouseAssociationPlan.new(actor: actor) # authorizes (active, manage_branches)
    end

    def business = @plan.business

    # Read-only. One Line per pair, in the given order.
    def review
      @pairs.map { |pair| check(pair, plan: @plan) }
    end

    # Writes only if every pair passes review; each pair is then re-checked
    # under its locks in its own transaction. Returns one Line per pair.
    def execute!
      refused = review.select(&:refused?)
      raise InputError, "#{refused.size} pair(s) refused — nothing was written: #{refused.map { "#{_1.pair} (#{_1.reason})" }.join('; ')}" if refused.any?

      @pairs.map { |pair| execute_pair(pair) }
    end

    private

    def parse(value, required:)
      tokens = value.to_s.split(",").map(&:strip).reject(&:empty?)
      raise InputError, "PAIRS is required (location_id:warehouse_id,…)" if required && tokens.empty?

      tokens.map do |token|
        match = PAIR.match(token) or raise InputError, "malformed pair #{token.inspect} — expected location_id:warehouse_id"
        Pair.new(location_id: match[1].to_i, warehouse_id: match[2].to_i)
      end
    end

    def check_input!(approved_business_ids)
      approved = approved_business_ids.to_s.split(",").map(&:strip).reject(&:empty?)
      raise InputError, "business ##{@actor&.business_id} is not in APPROVED_BUSINESS_IDS" unless approved.include?(@actor&.business_id.to_s)

      duplicate = ->(key) { @pairs.group_by(&key).select { |_, group| group.size > 1 }.keys }
      if (locations = duplicate.call(:location_id)).any?
        raise InputError, "location(s) #{locations.join(', ')} named more than once — a Location has at most one warehouse"
      end
      if (warehouses = duplicate.call(:warehouse_id)).any?
        raise InputError, "warehouse(s) #{warehouses.join(', ')} named more than once — a warehouse belongs to one Location"
      end
      stray = @manual_pairs.map(&:to_s) - @pairs.map(&:to_s)
      raise InputError, "MANUAL_PAIRS #{stray.join(', ')} not among PAIRS" if stray.any?
    end

    # The checks of one pair against the database as it is (under the locks
    # when called from #execute_pair). Returns a Line; never writes.
    def check(pair, plan:)
      manual    = @manual_pairs.any? { _1.to_s == pair.to_s }
      location  = Branch.find_by(id: pair.location_id, business_id: business.id)
      warehouse = Warehouse.find_by(id: pair.warehouse_id, business_id: business.id)
      line = ->(status, reason) { Line.new(pair: pair, status: status, reason: reason, manual: manual,
                                           location_name: location&.name, warehouse_name: warehouse&.name) }

      return line.("REFUSED", "location ##{pair.location_id} not found in business ##{business.id}") if location.nil?
      return line.("REFUSED", "warehouse ##{pair.warehouse_id} not found in business ##{business.id}") if warehouse.nil?
      return line.("REFUSED", "the transit warehouse is never linked to a Location") if warehouse.transit?
      return line.("ALREADY_ASSOCIATED", "already linked — nothing to do") if warehouse.associated_branch_id == location.id
      return line.("REFUSED", "warehouse is already linked to location ##{warehouse.associated_branch_id} — never overwritten") if warehouse.associated_branch_id
      if (linked = Warehouse.where(business_id: business.id).associated_with(location.id).first)
        return line.("REFUSED", "location is already linked to warehouse ##{linked.id} #{linked.name} — never overwritten")
      end
      return line.("REFUSED", "warehouse is inactive") unless warehouse.active?
      if warehouse.kind_branch? && warehouse.branch_id != location.id
        return line.("REFUSED", "warehouse is owned by location ##{warehouse.branch_id} — it can only be linked to its owner")
      end

      entry = plan.entries.find { |e| e.location.id == location.id }
      unless manual || (entry&.proposed? && entry.proposed.id == warehouse.id)
        return line.("REFUSED", "not the plan's proposal (#{entry&.status}: #{entry&.reason}) — list it in MANUAL_PAIRS once approved")
      end

      line.("WOULD_ASSOCIATE", manual ? "manually approved pair" : "the plan's proposal")
    end

    def execute_pair(pair)
      outcome = nil
      Warehouse.transaction do
        Business.where(id: business.id).lock(LOCK).pick(:id)
        Branch.where(id: pair.location_id, business_id: business.id).lock(LOCK).pick(:id)
        Warehouse.where(business_id: business.id)
                 .where(id: pair.warehouse_id).or(Warehouse.where(business_id: business.id, associated_branch_id: pair.location_id))
                 .order(:id).lock.pluck(:id)

        checked = check(pair, plan: LocationWarehouseAssociationPlan.new(actor: @actor))
        next outcome = checked.tap { _1.status = "FAILED" } if checked.refused?
        next outcome = checked if checked.status == "ALREADY_ASSOCIATED"

        result = LocationWarehouseAssociation.new(actor: @actor)
                                             .call(branch_id: pair.location_id, warehouse_id: pair.warehouse_id, source: AUDIT_SOURCE)
        unless result.ok?
          outcome = checked.tap { |l| l.status = "FAILED"; l.reason = result.error }
          raise ActiveRecord::Rollback
        end
        outcome = checked.tap { |l| l.status = "ASSOCIATED"; l.reason = "linked (audited associate_location)" }
      end
      outcome
    end
  end
end
