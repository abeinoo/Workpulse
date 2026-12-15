module Payroll
  # The single create path of a standalone payroll adjustment (the Adjustments
  # form and POST /api/v1/adjustments). Builds the adjustment for the actor's
  # business — created by the actor, always Pending (a different approver is
  # required, D-2) — for the payroll month given as period_key "YYYY-M" or as
  # period_month / period_year; there is no silent default month.
  #
  # Authorization stays with the caller: build, `authorize creator.adjustment`
  # (PayrollAdjustmentPolicy#create? — manage_adjustments and the employee in its
  # scope, P2-5), then #save.
  class StandaloneAdjustmentCreator
    Result = Struct.new(:ok, :record, keyword_init: true) { def ok? = ok }

    FIELDS = %w[adjustment_type amount reason user_id period_month period_year already_paid payment_method paid_at].freeze

    attr_reader :adjustment

    def initialize(actor:, attributes:)
      attributes  = attributes.to_h.stringify_keys
      @adjustment = PayrollAdjustment.new(attributes.slice(*FIELDS))
      apply_period_key(attributes["period_key"])
      @adjustment.business      = actor.business
      @adjustment.created_by    = actor
      @adjustment.review_status = "pending_review"
    end

    def save
      Result.new(ok: @adjustment.save, record: @adjustment)
    end

    private

    def apply_period_key(key)
      return unless key.to_s =~ /\A(\d{4})-(\d{1,2})\z/

      @adjustment.period_year  = Regexp.last_match(1).to_i
      @adjustment.period_month = Regexp.last_match(2).to_i
    end
  end
end
