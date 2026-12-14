module Api
  module V1
    # Salary-advance payment and the punch-correction prefill (standard contract):
    #   PATCH /api/v1/employee_requests/:id/pay        Requests::Approver.pay
    #   POST  /api/v1/employee_requests/bulk_pay       Requests::BulkPaymentService
    #   GET   /api/v1/employee_requests/attendance_for_date
    # Payment needs pay_advances (EmployeeRequestPolicy#pay? / #bulk_pay?); a
    # request is only ever selected through policy_scope (the caller's data
    # scope). The prefill reads the work date's punches of the caller, or of an
    # employee they may submit on behalf of (EmployeeRequestPolicy.requestable_employees).
    class RequestPaymentsController < BaseController
      standard_api_contract!

      MAX_BULK = 500

      def pay
        request_record = policy_scope(EmployeeRequest).find(params[:id])
        authorize request_record, :pay?
        result = Requests::Approver.pay(request: request_record, paid_by: current_user,
                                        paid_at: params[:paid_at].presence, note: params[:note].presence)
        return render_api_error(:business_rule_violation, message: result.error) unless result.success?

        render_api_success(payment_json(result.request.reload))
      end

      def bulk_pay
        authorize EmployeeRequest, :bulk_pay?
        ids = Array(params[:request_ids]).map(&:to_s)
        return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request")) unless ids.size.between?(1, MAX_BULK)

        requests = policy_scope(EmployeeRequest).includes(:user, :advance).where(id: ids)
        result = Requests::BulkPaymentService.call(requests: requests.to_a, paid_by: current_user,
                                                   paid_at: params[:paid_at], notes: params[:notes])
        render_api_success({
          paid:         result.paid.map(&:id),
          skipped:      result.skipped.map { |s| { id: s.request.id, reason: s.reason.to_s } },
          not_found:    ids.map(&:to_i) - requests.map(&:id),
          paid_at:      result.paid_at&.iso8601,
          total_amount: result.total_amount.to_d.to_s
        })
      end

      def attendance_for_date
        employee = params[:for_user_id].present? ? EmployeeRequestPolicy.requestable_employees(current_user).find_by(id: params[:for_user_id]) : current_user
        return render_api_error(:not_found) unless employee

        date = Date.iso8601(params[:work_date].to_s) rescue nil
        return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request")) unless date

        probe = EmployeeRequest.new(user: employee, request_type: "punch_correction", requested_for_date: date)
        authorize probe, :attendance_for_date?

        day = Requests::RequestFormReads.attendance_day(user: employee, date: date)
        tz  = employee.business.timezone_object
        render_api_success({
          user_id:   employee.id,
          work_date: date.iso8601,
          found:     !day.nil? && !day.deleted?,
          deleted:   day&.deleted? || false,
          check_in:  day&.check_in_at&.in_time_zone(tz)&.strftime("%H:%M"),
          check_out: day&.check_out_at&.in_time_zone(tz)&.strftime("%H:%M")
        })
      end

      private

      def payment_json(request_record)
        { id: request_record.id, status: request_record.status, request_type: request_record.request_type,
          amount: request_record.amount&.to_d&.to_s, reviewed_by_id: request_record.reviewed_by_id,
          reviewed_at: request_record.reviewed_at&.iso8601 }
      end
    end
  end
end
