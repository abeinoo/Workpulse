module Api
  module V1
    # A standalone payroll adjustment (bonus / deduction request) for
    # /api/v1/adjustments. Amounts are decimal strings.
    class AdjustmentSerializer
      def self.one(adjustment)
        {
          id:                adjustment.id,
          employee:          adjustment.user && { id: adjustment.user.id, full_name: adjustment.user.full_name },
          adjustment_type:   adjustment.adjustment_type,
          positive:          adjustment.positive?,
          amount:            adjustment.amount.to_d.to_s,
          reason:            adjustment.reason,
          period_month:      adjustment.period_month,
          period_year:       adjustment.period_year,
          payroll_period_id: adjustment.payroll_period_id,
          review_status:     adjustment.review_status,
          already_paid:      adjustment.already_paid?,
          created_by_id:     adjustment.created_by_id,
          approved_by_id:    adjustment.approved_by_id,
          approved_at:       adjustment.approved_at&.iso8601,
          rejected_by_id:    adjustment.rejected_by_id,
          rejected_at:       adjustment.rejected_at&.iso8601,
          review_notes:      adjustment.review_notes,
          created_at:        adjustment.created_at.iso8601
        }
      end

      def self.many(adjustments) = adjustments.map { one(_1) }
    end
  end
end
