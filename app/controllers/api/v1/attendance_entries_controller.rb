module Api
  module V1
    # Attendance record writes beyond the time adjustment (standard contract):
    #   POST   /api/v1/attendance_records        manual entry  (Attendance::ManualEntryService)
    #   POST   /api/v1/attendance_records/bulk   bulk grid     (Attendance::BulkManualEntryService)
    #   DELETE /api/v1/attendance_records/:id    soft delete   (Attendance::RecordDeleter)
    # Entry needs manage_attendance and an employee inside
    # AttendanceRecordPolicy.entry_employees (the web picker's rule). Deletion
    # needs delete_attendance within its own scope (AttendanceRecordPolicy#destroy?).
    # Times are local "HH:MM" in the business timezone; a check-out at or before
    # the check-in is the next calendar day (overnight shift).
    class AttendanceEntriesController < BaseController
      standard_api_contract!

      MAX_BULK_ROWS = 500

      def create
        authorize AttendanceRecord, :create?
        employee = AttendanceRecordPolicy.entry_employees(current_user).find_by(id: entry_params[:user_id])
        return render_api_error(:not_found) unless employee

        result = Attendance::ManualEntryService.call(
          employee: employee, created_by: current_user, work_date: entry_params[:work_date],
          check_in: entry_params[:check_in], check_out: entry_params[:check_out], notes: entry_params[:notes]
        )
        return render_api_error(:business_rule_violation, message: result.error) unless result.success?

        render_api_success(AttendanceEntrySerializer.one(result.record), status: :created)
      end

      def bulk
        authorize AttendanceRecord, :create?
        rows = bulk_rows
        return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request")) if rows.nil?

        result = Attendance::BulkManualEntryService.new(
          rows: rows, business: current_user.business, created_by: current_user,
          allowed_user_ids: AttendanceRecordPolicy.entry_employees(current_user).ids, source: "bulk_manual"
        ).call

        if result.success?
          render_api_success({ created: result.count, locked: result.locked_count }, status: :created)
        else
          details = result.row_errors.map do |row|
            { field: row.index.nil? ? "rows" : "rows.#{row.index}", code: "invalid", message: Array(row.messages).join(" ") }
          end
          render_api_error(:validation_failed, details: details)
        end
      end

      def destroy
        record = policy_scope(AttendanceRecord).find(params[:id])
        authorize record
        result = Attendance::RecordDeleter.call(record: record, deleted_by: current_user, reason: params[:reason])
        return render_api_error(:business_rule_violation, message: result.error) unless result.success?

        render_api_success({ id: record.id, deleted: true })
      end

      private

      def entry_params
        @entry_params ||= params.require(:attendance_record).permit(:user_id, :work_date, :check_in, :check_out, :notes)
      end

      # [{ user_id:, work_date:, check_in:, check_out:, notes: }] or nil when malformed.
      def bulk_rows
        raw = params[:rows]
        return nil unless raw.is_a?(Array) && raw.size.between?(1, MAX_BULK_ROWS)

        raw.map do |row|
          return nil unless row.respond_to?(:permit)

          row.permit(:user_id, :work_date, :check_in, :check_out, :notes).to_h.symbolize_keys
        end
      end
    end
  end
end
