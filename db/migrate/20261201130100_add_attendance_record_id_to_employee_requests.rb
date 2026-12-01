# The exact attendance record an approved fingerprint correction changed or
# created (persisted at approval by Requests::PunchCorrectionApplier), so that
# cancellation restores — or soft-deletes — that record and never another
# record of the same employee and work date.
#
# Nullable, no default, no backfill: requests approved before this column keep
# NULL and cancel as they always have (a punch edit: the record it was
# submitted against; a legacy correction: the work date's active record). No
# foreign key: attendance_records belong to Attendance & Payroll (a
# cross-domain reference, like submitted_attendance_record_id), and a
# soft-deleted record is never removed.
class AddAttendanceRecordIdToEmployeeRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :employee_requests, :attendance_record_id, :bigint
  end
end
