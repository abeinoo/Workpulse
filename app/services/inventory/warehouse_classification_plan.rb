module Inventory
  # Rollout step 1 (2026-12-02, runbook docs/inventory/branch_warehouse_rollout.md):
  # a READ-ONLY review of every UNCLASSIFIED warehouse (kind NULL) of the
  # actor's business, before any branch warehouse is backfilled — so a
  # warehouse that already IS a branch's physical site is classified to that
  # branch (WarehouseManager#classify, audited, with a reason) instead of the
  # backfill creating an empty duplicate next to it.
  #
  # For each unclassified warehouse it reports its stock and history and the
  # active branches WITHOUT a branch warehouse whose name it matches (case-,
  # punctuation- and "– المخزن"-insensitive containment either way). It never
  # decides: the verdict only says what a person must confirm.
  #
  #   SINGLE_CANDIDATE  exactly one branch matches — confirm it is the same site,
  #                     then classify it to that branch (or as central)
  #   AMBIGUOUS         several branches match — decide manually
  #   NO_CANDIDATE      no branch matches — classify as central, or to the
  #                     branch it physically belongs to, after manual review
  #
  # Bound to an actor who may see the business's branches (BranchPolicy#index?);
  # only that business is read. Writes nothing, ever.
  class WarehouseClassificationPlan
    class Refused < StandardError; end

    Candidate = Struct.new(:id, :name, :branch_type, keyword_init: true)
    Entry = Struct.new(:warehouse_id, :warehouse_name, :status, :on_hand_quantity, :movement_count,
                       :document_count, :candidates, :reason, keyword_init: true)

    SUFFIX = "– المخزن".freeze

    def self.normalize(name)
      name.to_s.downcase.delete_suffix(SUFFIX).gsub(/[[:punct:]–—]+/, " ").squeeze(" ").strip
    end

    # The one name-matching rule: equal or contained either way, after
    # normalization; names under 3 characters never match.
    def self.matches?(warehouse_name, branch_name)
      w = normalize(warehouse_name)
      b = normalize(branch_name)
      return false if w.length < 3 || b.length < 3

      w == b || w.include?(b) || b.include?(w)
    end

    def initialize(actor:)
      @actor = actor
    end

    def entries
      raise Refused, I18n.t("inventory.warehouses.backfill.errors.not_authorized") unless @actor&.active? && BranchPolicy.new(@actor, Branch).index?

      warehouses = Warehouse.where(business_id: @actor.business_id, kind: nil).order(:name).to_a
      return [] if warehouses.empty?

      ids       = warehouses.map(&:id)
      on_hand   = InventoryMovement.where(warehouse_id: ids)
                                   .group(:warehouse_id).sum(Arel.sql("CASE WHEN direction = 'in' THEN quantity ELSE -quantity END"))
      movements = InventoryMovement.where(warehouse_id: ids).group(:warehouse_id).count
      documents = ids.index_with { |id| WarehouseManager::REFERENCES.except(:inventory_movements).count { |_, rel| rel.call(id).exists? } }

      warehouses.map do |warehouse|
        matches = candidates.select { |branch| self.class.matches?(warehouse.name, branch.name) }
        status  = case matches.size
        when 0 then "NO_CANDIDATE"
        when 1 then "SINGLE_CANDIDATE"
        else "AMBIGUOUS"
        end
        Entry.new(warehouse_id: warehouse.id, warehouse_name: warehouse.name, status: status,
                  on_hand_quantity: on_hand[warehouse.id] || 0, movement_count: movements[warehouse.id] || 0,
                  document_count: documents[warehouse.id], reason: reason_for(status),
                  candidates: matches.map { |b| Candidate.new(id: b.id, name: b.name, branch_type: b.branch_type) })
      end
    end

    private

    # Active branches (any type) of the business that do not own a warehouse yet.
    def candidates
      @candidates ||= Branch.where(business_id: @actor.business_id, active: true)
                            .where.not(id: Warehouse.where.not(branch_id: nil).select(:branch_id))
                            .order(:name).to_a
    end

    def reason_for(status)
      case status
      when "SINGLE_CANDIDATE" then "confirm it is this branch's physical site, then classify it to the branch (or as central)"
      when "AMBIGUOUS"        then "several branches match — decide manually; never guess"
      else                         "no branch matches — classify as central, or to its branch after manual review"
      end
    end
  end
end
