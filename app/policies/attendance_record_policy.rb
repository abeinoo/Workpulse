class AttendanceRecordPolicy < ApplicationPolicy
  def index?   = true  # scope handles isolation
  def show?    = can?(:view_attendance) || own_record?
  def create?  = can?(:manage_attendance)  # manual entry by authorized users
  def update?  = can?(:manage_attendance)
  def destroy? = can?(:delete_attendance)

  # Class-level gate for the per-employee attendance summary report
  # (GET /api/v1/reports/attendance). Attendance data needs view_attendance —
  # view_employees / manage_employees alone never admit it (permissions audit
  # 2026-11-28 F2). Which branches the report covers stays the caller's
  # view_attendance branch scope, resolved in the controller. Never reads
  # `record` (it is the AttendanceRecord class).
  def summary_report? = can?(:view_attendance)

  class Scope < ApplicationPolicy::Scope
    def resolve
      if user.can?(:view_attendance)
        filter_by_data_scope(scope.active.for_business(user.business), :view_attendance)
      else
        scope.active.where(user_id: user.id)
      end
    end
  end

  private

  def own_record?
    record.user_id == user.id
  end
end
