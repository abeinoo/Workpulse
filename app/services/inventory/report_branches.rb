module Inventory
  # The branches an inventory report's branch filter offers a viewer — from
  # facts only, never a supply relationship (2026-12-02: warehouse ↔ branch
  # supply links were retired):
  #
  #   * branches that OWN a warehouse the viewer may report on
  #     (Warehouse.branch_id of a kind "branch" warehouse), and
  #   * branches the ledger attributes consumption to inside those warehouses
  #     (Inventory::ConsumptionLedger::BRANCH_SQL — e.g. a Stock Issue from a
  #     central warehouse whose beneficiary is that branch).
  #
  # Restricted to warehouse_ids (nil = every warehouse, owners): a filter can
  # only ever narrow what the viewer already sees, never widen it.
  class ReportBranches
    def initialize(business, warehouse_ids: nil)
      @business      = business
      @warehouse_ids = warehouse_ids
    end

    def branches
      @business.branches.where(id: branch_ids).order(:name)
    end

    def branch_ids
      @branch_ids ||= (owner_branch_ids + attributed_branch_ids).uniq
    end

    # { branch_id => warehouse_id } of the branch warehouses in scope.
    def owned_warehouse_ids
      @owned_warehouse_ids ||= owned.pluck(:branch_id, :id).to_h
    end

    private

    def owned
      rel = Warehouse.where(business_id: @business.id, kind: "branch").where.not(branch_id: nil)
      @warehouse_ids ? rel.where(id: @warehouse_ids) : rel
    end

    def owner_branch_ids = owned_warehouse_ids.keys

    def attributed_branch_ids
      ConsumptionLedger.new(@business, reasons: ConsumptionLedger::ALL_CONSUMPTION, warehouse_ids: @warehouse_ids)
                       .attributed_branch_ids
    end
  end
end
