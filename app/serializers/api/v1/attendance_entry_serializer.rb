module Api
  module V1
    # An attendance record created through /api/v1 (standard contract).
    # Times are ISO-8601 with offset; work_date is the business date.
    class AttendanceEntrySerializer
      def self.one(record)
        {
          id:            record.id,
          user_id:       record.user_id,
          branch_id:     record.branch_id,
          work_date:     record.work_date.iso8601,
          check_in_at:   record.check_in_at&.iso8601,
          check_out_at:  record.check_out_at&.iso8601,
          status:        record.status,
          worked_minutes: record.worked_minutes,
          late_minutes:  record.late_minutes,
          early_leave_minutes: record.early_leave_minutes,
          check_in_source: record.check_in_source
        }
      end
    end
  end
end
