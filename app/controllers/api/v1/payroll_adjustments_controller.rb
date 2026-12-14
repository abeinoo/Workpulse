module Api
  module V1
    class PayrollAdjustmentsController < BaseController
      before_action :set_period

      def index
        authorize PayrollAdjustment
        adjustments = policy_scope(PayrollAdjustment)
                        .where(payroll_period: @period)
                        .includes(:user, :created_by)
                        .order(created_at: :desc)
        render_success(adjustments.map { |a| adjustment_json(a) })
      end

      # A review-time adjustment on one employee's entry in this period, recorded
      # exactly as the web form records one (Payroll::ReviewAdjustmentCreator):
      # always pending, owners included, until a different user holding
      # approve_adjustments approves it; written together with its line item,
      # the entry's totals and the payroll audit row, or not at all.
      #
      # The employee must have an entry in this period that the caller can see
      # (PayrollEntryPolicy::Scope) and be inside the caller's manage_adjustments
      # employee scope (or be the caller); anything else is a generic 404.
      def create
        return render_error(t("payroll_adjustments.api.user_required")) if adjustment_params[:user_id].blank?

        entry = policy_scope(PayrollEntry).where(payroll_period: @period).find_by!(user_id: adjustment_params[:user_id])
        # Payroll lock: no new adjustments once the period has been processed/closed.
        return render_error(t("adjustments.errors.period_processed")) if @period.locked?

        # An employee outside the caller's manage_adjustments scope is a generic
        # 404, decided before the policy (which refuses them too) answers 403.
        if current_user.can?(:manage_adjustments) &&
           !PayrollAdjustmentPolicy.adjustable_employee?(current_user, entry.user_id)
          raise ActiveRecord::RecordNotFound
        end
        authorize adjustment_for_authorization(entry)

        amount = Payroll::AmountInput.parse(adjustment_params[:amount])
        return render_error(t("payroll_adjustments.api.invalid_amount")) if amount.nil?
        # adjustment_type is an enum: an unknown value would raise, not validate.
        unless PayrollAdjustment::ADJUSTMENT_TYPES.include?(adjustment_params[:adjustment_type])
          return render_error(t("payroll_adjustments.api.invalid_adjustment_type",
                                types: PayrollAdjustment::ADJUSTMENT_TYPES.join(", ")))
        end

        result = Payroll::ReviewAdjustmentCreator.call(
          actor: current_user, entry_id: entry.id,
          attributes: adjustment_params.slice(:adjustment_type, :reason).to_h.merge(amount: amount)
        )
        return render_error(result.error) unless result.ok?

        render_success(adjustment_json(result.record), status: :created)
      end

      def destroy
        adjustment = policy_scope(PayrollAdjustment).find(params[:id])
        authorize adjustment

        ActiveRecord::Base.transaction do
          log_adjustment_action!(:adjustment_removed, adjustment)
          Payroll::AdjustmentRemover.call(adjustment: adjustment)
          adjustment.destroy!
        end
        render_success({ message: "Adjustment removed" })
      end

      private

      def set_period
        @period = policy_scope(PayrollPeriod).find(params[:payroll_period_id])
      end

      def adjustment_params
        params.require(:payroll_adjustment).permit(:user_id, :adjustment_type, :amount, :reason)
      end

      # Built only for PayrollAdjustmentPolicy#create? (manage_adjustments, the
      # caller's business, an unlocked period, the employee); never saved.
      def adjustment_for_authorization(entry)
        PayrollAdjustment.new(business: current_user.business, payroll_period: @period, user: entry.user,
                              period_month: @period.period_month, period_year: @period.period_year)
      end

      def adjustment_json(adjustment)
        adjustment.slice(:id, :adjustment_type, :amount, :reason, :review_status, :created_at).merge(
          user_id:        adjustment.user_id,
          created_by_id:  adjustment.created_by_id,
          payroll_period_id: adjustment.payroll_period_id
        )
      end

      def log_adjustment_action!(action, adjustment)
        PayrollAuditLog.create!(
          payroll_period: @period,
          actor:          current_user,
          action_type:    action,
          metadata:       {
            adjustment_id:   adjustment.id,
            adjustment_type: adjustment.adjustment_type,
            amount:          adjustment.amount,
            user_id:         adjustment.user_id
          }.to_json
        )
      end
    end
  end
end
