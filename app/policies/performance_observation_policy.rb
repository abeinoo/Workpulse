class PerformanceObservationPolicy < ApplicationPolicy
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
