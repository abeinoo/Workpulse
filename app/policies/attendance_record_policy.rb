class AttendanceRecordPolicy < ApplicationPolicy
  def index?   = true  # scope handles isolation
  def show?    = can?(:view_attendance) || own_record?
  def create?  = can?(:manage_attendance)  # manual entry by authorized users
  # An edit or a deletion needs the writing permission AND its own scope over
  # the record's employee — never the view_attendance scope the record was
  # loaded through, which may be wider (P2-3).
  def update?  = writable_record?(:manage_attendance)
  def destroy? = writable_record?(:delete_attendance)

  # The employees whose attendance `user` may write through `permission`: the
  # employees its scope reaches (EmployeeScope) plus the user's own, as the
  # record scope adds the user's own records. Nobody without the permission.
  # The single rule for record edits, deletion and the punch CSV import.
  # The active employees `user` may ENTER attendance for (manual entry, bulk
  # grid, attendance CSV import): manage_attendance required; the scope resolves
  # from the most specific permission held (manage → view_attendance →
  # view_employees). Used for the employee picker and every allowed_user_ids
  # guard (web and /api/v1), so they always agree.
  def self.entry_employees(user)
    return User.none unless user.can?(:manage_attendance)

    EmployeeScope.new(user)
                 .for_permissions(:manage_attendance, :view_attendance, :view_employees)
                 .active.order(:first_name, :last_name)
  end

  def self.writable_employees(user, permission = :manage_attendance)
    return User.none unless user.can?(permission)

    employees = User.where(business_id: user.business_id)
    in_scope  = EmployeeScope.new(user).for_permission(permission).select(:id)
    employees.where(id: in_scope).or(employees.where(id: user.id))
  end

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

  def writable_record?(permission)
    return false if record.is_a?(Class)

    self.class.writable_employees(user, permission).exists?(id: record.user_id)
  end

  def own_record?
    record.user_id == user.id
  end
end
