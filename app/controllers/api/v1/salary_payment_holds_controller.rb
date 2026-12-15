module Api
  module V1
    # Salary Payment Holds (standard contract) — the employee page's hold
    # workflow. Listing: view_salary_payment_holds, rows limited to
    # SalaryPaymentHoldPolicy.viewable_employees. Placing / releasing:
    # SalaryPaymentHoldPolicy#create? / #release? through Payroll::SalaryHoldCreator /
    # Payroll::SalaryHoldReleaser (audited; one active hold per employee).
    class SalaryPaymentHoldsController < BaseController
      standard_api_contract!

      STATUSES = %w[active released all].freeze

      def index
        authorize SalaryPaymentHold, :index?
        status = params[:status].presence || "active"
        return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request")) unless STATUSES.include?(status)

        holds = SalaryPaymentHold.where(business_id: current_user.business_id)
                                 .where(user_id: SalaryPaymentHoldPolicy.viewable_employees(current_user).select(:id))
                                 .includes(:user).order(created_at: :desc, id: :desc)
        holds = holds.where(user_id: params[:user_id]) if params[:user_id].present?
        holds = holds.public_send(status) unless status == "all"
        holds, pagination = paginate_if_requested(holds)
        render_api_success(holds.map { serialize(_1) }, meta: pagination ? { pagination: pagination } : {})
      end

      def create
        employee = User.where(business_id: current_user.business_id).find(hold_params[:user_id])
        authorize SalaryPaymentHold.new(business_id: current_user.business_id, user_id: employee.id), :create?
        result = Payroll::SalaryHoldCreator.new(actor: current_user, user_id: employee.id, reason: hold_params[:reason],
                                                effective_from: hold_params[:effective_from], notes: hold_params[:notes]).call
        return render_api_error(:business_rule_violation, message: result.error) unless result.ok?

        render_api_success(serialize(result.record), status: :created)
      end

      def release
        hold = SalaryPaymentHold.where(business_id: current_user.business_id).find(params[:id])
        authorize hold, :release?
        result = Payroll::SalaryHoldReleaser.new(actor: current_user, hold_id: hold.id,
                                                 release_reason: params[:release_reason]).call
        return render_api_error(:business_rule_violation, message: result.error) unless result.ok?

        render_api_success(serialize(result.record.reload))
      end

      private

      def hold_params
        @hold_params ||= params.require(:salary_payment_hold).permit(:user_id, :reason, :effective_from, :notes)
      end

      def serialize(hold)
        {
          id: hold.id, employee: { id: hold.user.id, full_name: hold.user.full_name },
          effective_from: hold.effective_from&.iso8601, reason: hold.reason, notes: hold.notes,
          active: hold.active?, created_by_id: hold.created_by_id, created_at: hold.created_at.iso8601,
          released_at: hold.released_at&.iso8601, released_by_id: hold.released_by_id, release_reason: hold.release_reason
        }
      end
    end
  end
end
