module Inventory
  # The single entry point to confirm (receive into the warehouse) a draft
  # goods receipt: posts its stock movements. Purely an inventory event — it
  # never touches custody balances, settlements, or any other funding source.
  # The financial event already happened at approval time
  # (Inventory::GoodsReceiptApproval#approve!); confirmation only requires
  # that the receipt has already been approved.
  class GoodsReceiptConfirmationService
    include AuditLoggable

    Result = Struct.new(:ok, :receipt, :error, keyword_init: true) do
      def ok? = ok
    end

    def initialize(goods_receipt_id:, actor:)
      @goods_receipt_id = goods_receipt_id
      @actor            = actor
    end

    def call
      @receipt = GoodsReceipt.where(business_id: @actor.business_id).find(@goods_receipt_id)
      unless WarehouseReach.permits?(@actor, @receipt.warehouse_id, permissions: WarehousePermissions::RECEIPTS[:confirm]) # service-level reach (Phase 2)
        return Result.new(ok: false, receipt: @receipt, error: WarehouseReach.message)
      end

      @receipt.with_lock do
        return already_processed_error if @receipt.voided?
        return already_processed_error unless @receipt.draft?
        return not_approved_error unless @receipt.approval_approved?

        poster_result = GoodsReceiptPoster.new(@receipt, actor: @actor).call
        raise ActiveRecord::RecordInvalid, @receipt unless poster_result.ok?

        @receipt.status       = "confirmed"
        @receipt.confirmed_at = Time.current
        @receipt.confirmed_by = @actor
        @receipt.save!

        log_audit(actor: @actor, auditable: @receipt, action: "confirm",
                  changes: { status: %w[draft confirmed] })

        # Reflect the newly-posted quantities on the originating Purchase
        # Request, if any — never the other way around (PurchaseRequest never
        # posts inventory itself). No-op when this receipt isn't linked to one.
        @receipt.purchase_request&.sync_receiving_status!
      end

      Result.new(ok: true, receipt: @receipt)
    rescue ActiveRecord::RecordInvalid => e
      Result.new(ok: false, receipt: @receipt, error: e.record.errors.full_messages.to_sentence)
    rescue AuditLoggable::AuditWriteFailed => e
      # Fail-closed entries here: an N6 exception (receipt into an Inactive
      # pair) or an average-cost change (Inventory::AverageCost); the whole
      # confirmation rolled back with it.
      key = e.message.include?(Inventory::AverageCost::AUDIT_ACTION) ? "activerecord.errors.messages.average_cost_audit_failed" : "inventory.goods_receipts.errors.confirmation_audit_failed"
      Result.new(ok: false, receipt: @receipt, error: I18n.t(key))
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
      # PostgreSQL aborted this confirmation to break a lock cycle with another
      # one. Its whole transaction rolled back: the receipt is still a draft, no
      # stock was posted, and confirmation moves no money (that happened at
      # approval) — so confirming again by hand is safe. Never retried here.
      Result.new(ok: false, receipt: @receipt, error: I18n.t("inventory.goods_receipts.errors.confirmation_busy"))
    end

    private

    def already_processed_error
      Result.new(ok: false, receipt: @receipt,
                error: I18n.t("inventory.goods_receipts.errors.already_processed"))
    end

    def not_approved_error
      Result.new(ok: false, receipt: @receipt,
                error: I18n.t("inventory.goods_receipts.errors.not_approved"))
    end
  end
end
