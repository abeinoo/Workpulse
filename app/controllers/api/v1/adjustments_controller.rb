module Api
  module V1
    # Standalone payroll adjustments — the Adjustments screen's list and review
    # (standard contract). Visibility is PayrollAdjustmentPolicy::Scope (an
    # employee sees only their own approved adjustments; reviewers their scope).
    # Approving / rejecting — one or many — goes through Adjustments::BulkReview,
    # the screen's review path: approve_adjustments, never one's own adjustment
    # (Payroll::AdjustmentApproval), only pending rows, never in a locked period;
    # an approval is materialised into the payroll entry in the same transaction.
    #
    # Writes go through the screens' paths: create — Payroll::StandaloneAdjustmentCreator
    # (#create?: manage_adjustments and the employee in its scope; always Pending);
    # bulk — Adjustments::BulkCreateService over PayrollAdjustmentPolicy.entry_employees;
    # update — Payroll::AdjustmentEditor (#update?: approved adjustments, with
    # edit_approved_adjustments, never in a finalized period); delete — #destroy?
    # (pending, unlocked).
    class AdjustmentsController < BaseController
      standard_api_contract!

      MAX_BULK = 500
      STATUSES = %w[pending_review approved rejected].freeze

      before_action :set_adjustment, only: %i[show approve reject update destroy]

      CREATE_FIELDS = %i[user_id adjustment_type amount reason period_month period_year already_paid payment_method paid_at].freeze
      EDIT_FIELDS   = %i[adjustment_type amount reason period_month period_year].freeze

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

      def create
        creator = Payroll::StandaloneAdjustmentCreator.new(
          actor: current_user, attributes: params.require(:adjustment).permit(*CREATE_FIELDS)
        )
        authorize creator.adjustment, :create?
        result = creator.save
        return render_validation_errors(result.record) unless result.ok?

        render_api_success(AdjustmentSerializer.one(result.record), status: :created)
      end

      def update
        authorize @adjustment, :update?
        edit = params.require(:adjustment).permit(*EDIT_FIELDS).to_h
        if edit.key?("period_month") || edit.key?("period_year")
          edit["period_key"] = "#{edit.delete('period_year') || @adjustment.period_year}-#{edit.delete('period_month') || @adjustment.period_month}"
        end
        result = Payroll::AdjustmentEditor.call(adjustment_id: @adjustment.id, actor: current_user, params: edit)
        return render_api_success(AdjustmentSerializer.one(@adjustment.reload)) if result.ok?
        return render_api_error(:business_rule_violation, message: I18n.t("adjustments.errors.period_processed_edit")) if result.period_finalized?
        return render_api_error(:business_rule_violation, message: I18n.t("adjustments.errors.target_period_locked")) if result.target_period_locked?

        result.record&.errors&.any? ? render_validation_errors(result.record) : render_api_error(:business_rule_violation, message: result.error.to_s)
      end

      def destroy
        authorize @adjustment, :destroy?
        @adjustment.destroy!
        render_api_success({ id: @adjustment.id, deleted: true })
      end

      def bulk_create
        authorize PayrollAdjustment.new(business: current_user.business), :new?
        month = Integer(params[:period_month].to_s, 10, exception: false)
        year  = Integer(params[:period_year].to_s, 10, exception: false)
        rows  = params[:rows]
        unless month&.between?(1, 12) && year && rows.is_a?(Array) && rows.size.between?(1, MAX_BULK)
          return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request"))
        end

        rows = rows.map do |row|
          return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request")) unless row.respond_to?(:permit)

          row.permit(:user_id, :adjustment_type, :amount, :reason).to_h.merge("period_month" => month, "period_year" => year)
        end
        result = Adjustments::BulkCreateService.new(
          rows: rows, business: current_user.business, created_by: current_user,
          allowed_user_ids: PayrollAdjustmentPolicy.entry_employees(current_user).ids, import_source: "manual"
        ).call
        return render_api_success({ created: result.count, batch_id: result.batch_id }, status: :created) if result.success?

        details = result.row_errors.map do |row|
          { field: row.index.nil? ? "rows" : "rows.#{row.index}", code: "invalid", message: Array(row.messages).join(" ") }
        end
        render_api_error(:validation_failed, details: details)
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
