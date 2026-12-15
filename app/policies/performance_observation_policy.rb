class PerformanceObservationPolicy < ApplicationPolicy
  # Active employees `user` may observe (and pick in the Performance forms): the
  # branch scope of the first held permission among create_observations /
  # view_notes / view_performance_dashboard decides (All Branches and the owner:
  # everyone), plus the user themselves. Shared by the web pickers, the
  # observation services and /api/v1.
  def self.observable_employees(user)
    base = user.business.users.active
    ids  = EmployeeScope.new(user).for_permissions(:create_observations, :view_notes, :view_performance_dashboard).select(:id)
    base.where(id: ids).or(base.where(id: user.id))
  end

  def index?  = can?(:view_notes) || can?(:create_observations)
  def show?   = index? && same_business?
  def create? = can?(:create_observations)
  def new?    = create?

  # Observations are an audit trail: only the author (or the owner) may revise
  # or remove one, and only with the observation permission.
  def update?  = can?(:create_observations) && (record.observed_by_id == user.id || owner?)
  def destroy? = update?

  class Scope < ApplicationPolicy::Scope
    def resolve
      base = scope.for_business(user.business)

      filter_by_data_scope(base, :view_notes, :create_observations, user_id_column: :employee_id)
    end
  end
end
