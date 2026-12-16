class PerformanceReviewPolicy < ApplicationPolicy
  def index? = true # scope handles isolation (managers see scope, employees see own)

  # Managers with view_monthly_reviews see all reviews in their scope.
  # An employee may always see their OWN finalized reviews regardless of permissions.
  def show?
    return true if can?(:view_monthly_reviews) && same_business?
    own_finalized_review?
  end

  # DEC-Review (2026-12-16): every write action enforces its OWN permission and
  # that permission's OWN employee scope, independently — create / edit / submit /
  # delete: manage_reviews; finalize: finalize_reviews. Neither is inferred from
  # the other. A class record or a review without an employee yet (the form's
  # first step) checks the permission only; the services re-check the employee.
  def create? = can?(:manage_reviews) && employee_allowed?(:manage_reviews)
  def new?    = create?

  # Finalized reviews are locked. Edits require the review permission.
  def update? = can?(:manage_reviews) && !record.finalized? && employee_allowed?(:manage_reviews)
  def edit?   = update?

  def submit?   = can?(:manage_reviews) && record.draft? && employee_allowed?(:manage_reviews)
  # Self-review is not self-approval (owner clarification 2026-12-16): nobody —
  # the owner included — finalizes a review whose subject is themselves.
  def finalize? = can?(:finalize_reviews) && !record.finalized? && !own_review? && employee_allowed?(:finalize_reviews)

  # Employees of the business that `user` may act on with `permission`: the
  # employees that permission's own scope reaches. For manage_reviews also the
  # user themselves (self-assessment — the review picker has always offered the
  # reviewer); for finalize_reviews NEVER the user themselves (no self-approval).
  # None without the permission.
  def self.employees_for(user, permission)
    base = user.business.users
    return base.none unless user.can?(permission)

    scoped = base.where(id: EmployeeScope.new(user).for_permissions(permission).select(:id))
    permission.to_s == "finalize_reviews" ? scoped.where.not(id: user.id) : scoped.or(base.where(id: user.id))
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      base = scope.for_business(user.business)

      if user.can?(:view_monthly_reviews)
        filter_by_data_scope(base, :view_monthly_reviews, user_id_column: :employee_id)
      else
        # Plain employee: only their own finalized reviews.
        base.where(employee_id: user.id, status: "finalized")
      end
    end
  end

  private

  def own_review?
    !record.is_a?(Class) && record.employee_id == user.id
  end

  def own_finalized_review?
    record.employee_id == user.id && record.finalized?
  end

  def employee_allowed?(permission)
    return true if record.is_a?(Class) || record.employee_id.blank?

    self.class.employees_for(user, permission).exists?(id: record.employee_id)
  end
end
