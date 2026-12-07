class AttendanceRecordPolicy < ApplicationPolicy
  def index?   = true  # scope handles isolation
  def show?    = can?(:view_attendance) || own_record?
  def create?  = can?(:manage_attendance)  # manual entry by authorized users
  def update?  = can?(:manage_attendance)
  def destroy? = can?(:delete_attendance)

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
