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
  #   rollout.review    # read-only: one Line per pair (no locks)
  #   rollout.execute!  # all-or-nothing: every pair linked, or none
  #
  # Review statuses: WOULD_ASSOCIATE, ALREADY_ASSOCIATED (exactly this pair is
  # already linked — idempotent, nothing to write), REFUSED (with the reason).
  # Execute statuses: ASSOCIATED, ALREADY_ASSOCIATED; when the batch is rolled
  # back (BatchFailed): REFUSED / FAILED for the pair at fault, NOT_WRITTEN for
  # every other pair that would have been linked (an already-linked pair keeps
  # ALREADY_ASSOCIATED — it is unaffected either way).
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
  # #execute! is ONE transaction for the whole batch (P0 safety review):
  #   1. refuses to run inside a transaction the caller opened (it would be
  #      joined and its rollback swallowed) — it must own its transaction;
  #   2. locks, in the association service's order: the business row once
  #      (FOR NO KEY UPDATE), every named Location in ascending id order (FOR
  #      NO KEY UPDATE), then every named warehouse and every warehouse already
  #      linked to those Locations in ascending id order (FOR UPDATE);
  #   3. re-authorizes the actor (re-read: active, manage_branches) and
  #      re-checks EVERY pair under those locks — any refusal: nothing written;
  #   4. links each pair through Inventory::LocationWarehouseAssociation (its
  #      own authorization re-check, fail-closed audit "associate_location",
  #      source "rollout_pairs") — any failure rolls back every pair.
  # Expected refusals and failures raise BatchFailed with one Line per pair;
  # anything unexpected propagates (after the rollback) for the caller to
  # report. A pair already linked stays ALREADY_ASSOCIATED (idempotent).
  # Only warehouses.associated_branch_id is written — never kind, branch_id
  # (ownership), status, stock, movements or documents. Never run by a
  # migration, deploy or job: only by the rake task.
  class LocationWarehousePairRollout
    class InputError < StandardError; end

    # The batch was rolled back: nothing was written. #lines says why, per pair.
    class BatchFailed < StandardError
      attr_reader :lines

      def initialize(message, lines)
        super(message)
        @lines = lines
      end
    end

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

    # All-or-nothing (see the class comment). Returns one Line per pair
    # (ASSOCIATED / ALREADY_ASSOCIATED); raises BatchFailed (nothing written)
    # or InputError (refused before anything was locked).
    def execute!
      if Warehouse.connection.current_transaction.joinable?
        raise InputError, "refuses to run inside a transaction opened by the caller — run it on its own"
      end

      failure = nil
      lines   = nil
      Warehouse.transaction(requires_new: true) do
        lock_batch!
        actor = current_actor
        plan  = authorized_plan(actor)
        if plan.nil?
          failure = BatchFailed.new("actor ##{@actor.id} is no longer an active user who manages locations — nothing was written",
                                    not_written("actor not authorized"))
          raise ActiveRecord::Rollback
        end

        lines = @pairs.map { |pair| check(pair, plan: plan) }
        if lines.any?(&:refused?)
          lines.each { |line| line.status = "NOT_WRITTEN" unless line.refused? || line.status == "ALREADY_ASSOCIATED" }
          failure = BatchFailed.new("#{lines.count(&:refused?)} pair(s) refused under lock — nothing was written", lines)
          raise ActiveRecord::Rollback
        end

        lines.each do |line|
          next if line.status == "ALREADY_ASSOCIATED"

          result = LocationWarehouseAssociation.new(actor: current_actor)
                                               .call(branch_id: line.pair.location_id, warehouse_id: line.pair.warehouse_id,
                                                     source: AUDIT_SOURCE)
          if result.ok?
            line.status = "ASSOCIATED"
            line.reason = "linked (audited associate_location)"
          else
            line.status = "FAILED"
            line.reason = result.error
            lines.each { |other| other.status = "NOT_WRITTEN" unless other.equal?(line) || other.status == "ALREADY_ASSOCIATED" }
            failure = BatchFailed.new("pair #{line.pair} failed (#{result.error}) — the whole batch was rolled back, nothing was written", lines)
            raise ActiveRecord::Rollback
          end
        end
      end
      raise failure if failure

      lines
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

    # Business, then every named Location (ascending id), then every named
    # warehouse and every warehouse already linked to those Locations
    # (ascending id) — the order of LocationWarehouseAssociation#call, whose
    # own locks are then already held (re-entrant on this connection).
    def lock_batch!
      location_ids  = @pairs.map(&:location_id).uniq.sort
      warehouse_ids = @pairs.map(&:warehouse_id).uniq.sort
      Business.where(id: business.id).lock(LOCK).pick(:id)
      Branch.where(business_id: business.id, id: location_ids).order(:id).lock(LOCK).pluck(:id)
      own = Warehouse.where(business_id: business.id)
      own.where(id: warehouse_ids).or(own.where(associated_branch_id: location_ids)).order(:id).lock.pluck(:id)
    end

    # The actor as the database says now (permission role re-read).
    def current_actor = User.find(@actor.id)

    # The read-only plan, built only if the actor is still an active user who
    # manages locations; nil otherwise.
    def authorized_plan(actor)
      LocationWarehouseAssociationPlan.new(actor: actor)
    rescue LocationWarehouseAssociationPlan::Refused
      nil
    end

    # Every pair when the batch is refused before the pair checks ran (the
    # actor is no longer authorized). A pair that is already linked reports
    # ALREADY_ASSOCIATED (a read of the rows the batch holds locked; nothing
    # is checked or written), every other pair NOT_WRITTEN.
    def not_written(reason)
      linked = Warehouse.where(business_id: business.id, id: @pairs.map(&:warehouse_id))
                        .pluck(:id, :associated_branch_id).to_h
      @pairs.map do |pair|
        already = linked[pair.warehouse_id] == pair.location_id
        Line.new(pair: pair, status: already ? "ALREADY_ASSOCIATED" : "NOT_WRITTEN",
                 reason: already ? "already linked — nothing to do" : reason,
                 manual: @manual_pairs.any? { _1.to_s == pair.to_s })
      end
    end
  end
end
