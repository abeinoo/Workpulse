# Fingerprint correction requests without a correction type (2026-12-01): the
# employee edits the work date's attendance / departure times and only the
# punches that differ are corrected.
#
#   submitted_record_found        — the attendance record of the work date as
#   submitted_attendance_record_id  read on the server when the request was
#   submitted_check_in_at           submitted (never taken from the client):
#   submitted_check_out_at          change detection, and the concurrency
#                                   check at approval (a record changed,
#                                   created or removed since is refused).
#                                   A non-null submitted_record_found marks a
#                                   request of this workflow; legacy requests
#                                   (with a correction_type) keep it NULL.
#   approved_check_in_at /        — the final values applied at approval, only
#   approved_check_out_at           for the punches that changed.
#
# All nullable: existing requests are untouched.
class AddPunchSnapshotToEmployeeRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :employee_requests, :submitted_record_found,         :boolean
    add_column :employee_requests, :submitted_attendance_record_id, :bigint
    add_column :employee_requests, :submitted_check_in_at,          :datetime
    add_column :employee_requests, :submitted_check_out_at,         :datetime
    add_column :employee_requests, :approved_check_in_at,           :datetime
    add_column :employee_requests, :approved_check_out_at,          :datetime
  end
end
