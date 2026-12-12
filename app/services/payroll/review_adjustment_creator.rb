module Payroll
  # Records a review-time adjustment against one payroll entry: the single
  # write path for a manager-entered bonus, commission, penalty or deduction on
  # an entry, shared by the web form (PayrollAdjustmentsController#create) and
  # the API (PATCH /api/v1/payroll_periods/:id/payroll_entries/:id, bonus_amount).
  #
  # The adjustment always starts pending_review: it counts toward the entry's
  # net salary only once a different user holding approve_adjustments approves
  # it (Payroll::AdjustmentApproval). Authorization (PayrollAdjustmentPolicy#create?)
  # is the caller's job; this service enforces the data rules.
  #
  # One transaction: the adjustment, its line item, the entry's new totals and
  # the PayrollAuditLog row are written together or not at all. A finalized or
  # paid period is refused: PayrollAdjustment#pending_not_in_locked_period
  # reads the period row FOR SHARE inside this transaction, so a concurrent
  # finalization either waits for it or is seen by it.
  class ReviewAdjustmentCreator
    Result = Struct.new(:ok, :record, :error, keyword_init: true) do
      def ok? = ok
    end

    ATTRIBUTES = %i[adjustment_type amount reason already_paid payment_method paid_at].freeze

    def self.call(actor:, entry_id:, attributes:)
      new(actor: actor, entry_id: entry_id, attributes: attributes).call
    end

    def initialize(actor:, entry_id:, attributes:)
      @actor      = actor
      @entry_id   = entry_id
      @attributes = attributes.to_h.symbolize_keys.slice(*ATTRIBUTES)
    end

    def call
      entry      = PayrollEntry.joins(:payroll_period)
                               .where(payroll_periods: { business_id: @actor.business_id })
                               .find(@entry_id)
      adjustment = build(entry)

      ActiveRecord::Base.transaction do
        adjustment.save!
        entry.payroll_line_items.create!(
          item_type:     adjustment.line_item_type,
          amount:        adjustment.signed_amount,
          description:   adjustment.reason,
          source_type:   "PayrollAdjustment",
          source_id:     adjustment.id,
          review_status: adjustment.review_status,
          already_paid:  adjustment.already_paid?
        )
        entry.recalculate_totals!
        log!(adjustment, entry.payroll_period)
      end

      Result.new(ok: true, record: adjustment)
    rescue ActiveRecord::RecordInvalid => e
      message = e.record.errors.full_messages.join(", ")
      # A refusal from the line item, the entry or the audit row is shown on the
      # adjustment, the record the form renders.
      adjustment.errors.add(:base, message) unless e.record.equal?(adjustment)
      Result.new(ok: false, record: adjustment, error: message)
    end

    private

    def build(entry)
      period = entry.payroll_period
      PayrollAdjustment.new(@attributes).tap do |adjustment|
        adjustment.payroll_period = period
        adjustment.user           = entry.user
        adjustment.business       = @actor.business
        adjustment.period_month   = period.period_month
        adjustment.period_year    = period.period_year
        adjustment.created_by     = @actor
        # Never approved at creation, not even for the owner: the creator never
        # approves their own adjustment.
        adjustment.review_status  = "pending_review"
      end
    end

    def log!(adjustment, period)
      PayrollAuditLog.create!(
        payroll_period: period,
        actor:          @actor,
        action_type:    :adjustment_added,
        metadata:       {
          adjustment_id:   adjustment.id,
          adjustment_type: adjustment.adjustment_type,
          amount:          adjustment.amount,
          already_paid:    adjustment.already_paid?,
          user_id:         adjustment.user_id
        }.to_json
      )
    end
  end
end
