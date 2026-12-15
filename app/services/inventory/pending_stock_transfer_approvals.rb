module Inventory
  # The transfers waiting for THIS user's decision — the backend of the
  # inventory workspace's "Pending Approval" badge (no notification records
  # are written; notifications are deferred).
  #
  # Counted only when the user may approve (approve_stock_transfers; legacy
  # broad permissions never count) and only transfers of their business they
  # could approve — the destination in their approve scope, both ends for a
  # direct transfer (StockTransferWorkflow.approval_ends, 2026-11-29), exactly
  # what Inventory::StockTransferApproval would let them approve — so a count
  # never reveals another branch's or warehouse's activity.
  class PendingStockTransferApprovals
    def self.for(user) = new(user)

    def initialize(user)
      @user = user
    end

    def relation
      return StockTransfer.none unless @user && StockTransferAuthorization.permits?(@user, :approve)

      scope = StockTransfer.where(business_id: @user.business_id).pending_approval.active
      # DEC-1: one's own transfers (created or submitted) only with a
      # self-approval basis (owner, or self_approve_stock_transfers).
      unless StockTransferAuthorization.self_approval_basis(@user)
        scope = scope.where("stock_transfers.created_by_id IS DISTINCT FROM :me AND " \
                            "stock_transfers.submitted_by_id IS DISTINCT FROM :me", me: @user.id)
      end
      ids = @user.inventory_warehouse_ids(*WarehousePermissions.transfer(:approve))
      return scope if ids.nil?

      into_reach = scope.where(destination_warehouse_id: ids)
      into_reach.via_transit.or(into_reach.where(source_warehouse_id: ids))
    end

    def count = relation.count
  end
end
