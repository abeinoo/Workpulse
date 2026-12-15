module Api
  module V1
    # Standalone payroll adjustments — the Adjustments screen's list and review
    # (standard contract). Visibility is PayrollAdjustmentPolicy::Scope (an
    # employee sees only their own approved adjustments; reviewers their scope).
    # Approving / rejecting — one or many — goes through Adjustments::BulkReview,
    # the screen's review path: approve_adjustments, never one's own adjustment
    # (Payroll::AdjustmentApproval), only pending rows, never in a locked period;
    # an approval is materialised into the payroll entry in the same transaction.
    class AdjustmentsController < BaseController
      standard_api_contract!

      MAX_BULK = 500
      STATUSES = %w[pending_review approved rejected].freeze

      before_action :set_adjustment, only: %i[show approve reject]

      def index
        authorize PayrollAdjustment.new(business: current_user.business), :index?
        filters = list_filters
        return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request")) if filters.nil?

        adjustments = policy_scope(PayrollAdjustment).includes(:user)
                        .period_on_or_after(filters[:from]).period_on_or_before(filters[:to])
                        .by_type(filters[:type]).by_status(filters[:status]).for_user(filters[:user_id])
                        .order(created_at: :desc, id: :desc)
        adjustments, pagination = paginate_if_requested(adjustments)
        render_api_success(AdjustmentSerializer.many(adjustments), meta: pagination ? { pagination: pagination } : {})
      end

      def show
        authorize @adjustment
        render_api_success(AdjustmentSerializer.one(@adjustment))
      end

      def approve = review(:approve?, Adjustments::BulkReview.method(:approve))
      def reject  = review(:reject?, ->(adjustments:, reviewer:) {
        Adjustments::BulkReview.reject(adjustments: adjustments, reviewer: reviewer, notes: params[:review_notes].presence)
      })

      def bulk_approve = bulk(:bulk_approve?) { |rows| Adjustments::BulkReview.approve(adjustments: rows, reviewer: current_user) }

      def bulk_reject
        bulk(:bulk_reject?) do |rows|
          Adjustments::BulkReview.reject(adjustments: rows, reviewer: current_user, notes: params[:review_notes].presence)
        end
      end

      private

      def set_adjustment
        @adjustment = policy_scope(PayrollAdjustment).includes(:user).find(params[:id])
      end

      def review(permission, action)
        authorize @adjustment, permission
        result = action.call(adjustments: [ @adjustment ], reviewer: current_user)
        return render_api_success(AdjustmentSerializer.one(@adjustment.reload)) if result.succeeded == 1
        return render_api_error(:conflict) if result.skipped == 1

        render_api_error(:business_rule_violation, message: result.failures.first&.dig(:reason).to_s.presence)
      end

      def bulk(permission)
        authorize PayrollAdjustment.new(business: current_user.business), permission
        ids = Array(params[:adjustment_ids]).map(&:to_s)
        return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request")) unless ids.size.between?(1, MAX_BULK)

        rows   = policy_scope(PayrollAdjustment).where(id: ids).to_a
        result = yield(rows)
        render_api_success({
          succeeded: result.succeeded, skipped: result.skipped, failed: result.failed,
          failures:  result.failures.map { |f| { id: f[:id], reason: f[:reason].to_s } },
          not_found: ids.map(&:to_i) - rows.map(&:id)
        })
      end

      # nil when a filter value is malformed.
      def list_filters
        status = params[:status].presence
        type   = params[:adjustment_type].presence
        return nil if status && !STATUSES.include?(status)
        return nil if type && !PayrollAdjustment.adjustment_types.key?(type)

        from = parse_date(params[:from]) { return nil }
        to   = parse_date(params[:to]) { return nil }
        user_id = params[:user_id].presence && (Integer(params[:user_id].to_s, 10, exception: false) || (return nil))
        { status: status, type: type, from: from, to: to, user_id: user_id }
      end

      def parse_date(value)
        return nil if value.blank?

        Date.iso8601(value.to_s)
      rescue Date::Error
        yield
      end
    end
  end
end
