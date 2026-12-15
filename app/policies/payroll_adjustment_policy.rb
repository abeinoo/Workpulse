class PayrollAdjustmentPolicy < ApplicationPolicy
  def index?
    # Any authenticated user in the business may open the Adjustments collection.
    # What they actually see is decided by Scope, not here: employees get only their
    # own approved adjustments; managers/reviewers get their full reviewable scope.
    # `record` is a class for collection-level authorize (e.g. the API index).
    record.is_a?(Class) || same_business?
  end

  def show?
    return false unless same_business?

    # Reviewers (adjustment view/manage) and creators see the adjustment in any status —
    # reviewers need pending items to act on, creators see what they authored.
    return true if can?(:view_adjustments) || can?(:manage_adjustments)
    return true if record.created_by_id == user.id

    # A plain employee may view an adjustment about themselves only once it has been
    # approved — pending/rejected adjustments are not yet visible to the subject.
    record.user_id == user.id && record.approved?
  end

  def new?
    same_business? && can?(:manage_adjustments)
  end

  # The active employees `user` may pick when creating adjustments (form
  # picker, bulk grid, CSV import, /api/v1): the scope resolves most specific
  # first (manage_adjustments → view_adjustments → view_employees). Shared by
  # the web screens and the API so pickers and guards always agree.
  def self.entry_employees(user)
    EmployeeScope.new(user)
                 .for_permissions(:manage_adjustments, :view_adjustments, :view_employees)
                 .active.order(:first_name, :last_name)
  end

  # Instance-level only: whether this adjustment may be created depends on its
  # employee and period, so a class-level check is refused (never raises).
  # The employee must be inside the creator's manage_adjustments scope, or be
  # the creator — the same rule for the web form and the API.
  def create?
    return false if record.is_a?(Class)
    return false if period_locked?
    same_business? && can?(:manage_adjustments) && record.user.present? &&
      self.class.adjustable_employee?(user, record.user_id)
  end

  # Whether `user` may create an adjustment for `employee_id`: the employee is
  # the user, or inside the user's manage_adjustments employee scope.
  def self.adjustable_employee?(user, employee_id)
    employee_id == user.id || EmployeeScope.new(user).includes?(employee_id, :manage_adjustments)
  end

  def approve? = can_review?
  def reject?  = can_review?

  # Only approved adjustments may be edited, and only by users who hold the
  # dedicated edit_approved_adjustments permission. The period-finalized guard
  # lives in the service so the controller can render the appropriate guidance.
  def edit?
    return false unless same_business?
    return false unless record.approved?

    can?(:edit_approved_adjustments)
  end

  def update? = edit?

  # Bulk approve/reject gate the COLLECTION action: the user must hold
  # approve_adjustments at all. Per-record eligibility (creator ≠ approver, pending
  # only) is still enforced row-by-row by Adjustments::BulkReview, so employees —
  # who lack approve_adjustments — never get the actions, in the UI or via POST.
  def bulk_approve? = same_business? && can?(:approve_adjustments)
  def bulk_reject?  = same_business? && can?(:approve_adjustments)

  # Adjustment Analytics & Reports (the aggregate summary/insights surfaces) are
  # restricted to Business-scope users — owners and admins whose adjustments/payroll
  # authority spans the whole business. Branch- and area-scope managers and plain
  # employees are denied, so both the navigation entry and direct access are hidden.
  def analytics? = same_business? && business_scope_user?
  def reports?   = analytics?

  def destroy?
    return false if period_locked?
    return false unless record.pending_review?
    return false unless same_business?

    can?(:manage_adjustments)
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      business_scoped = scope.where(business: user.business)

      if user.can?(:view_adjustments) || user.can?(:manage_adjustments)
        # Reviewers/managers see their reviewable employee set (any status, so they
        # can act on pending items), plus anything they created or are the subject of.
        own = "payroll_adjustments.created_by_id = :me OR payroll_adjustments.user_id = :me"
        reviewable_ids = EmployeeScope.new(user).for_permissions(:view_adjustments, :manage_adjustments).select(:id)
        business_scoped.where(
          "payroll_adjustments.user_id IN (:ids) OR #{own}",
          ids: reviewable_ids, me: user.id
        )
      else
        # A plain employee sees ONLY their own adjustments, and only once approved —
        # pending/rejected adjustments about them are not yet visible to the subject.
        business_scoped.where(
          "payroll_adjustments.user_id = :me AND payroll_adjustments.review_status = 'approved'",
          me: user.id
        )
      end
    end
  end

  private

  # A "Business-scope" adjustments user: the owner, or a user whose
  # manage_adjustments / view_adjustments authority has the All Branches scope.
  # Any narrower or unresolvable scope does not qualify.
  def business_scope_user?
    return true if user.owner?

    %i[manage_adjustments view_adjustments].any? do |permission|
      user.can?(permission) && all_branches_for?(permission)
    end
  end

  def period_locked?
    period = record.respond_to?(:payroll_period) ? record.payroll_period : nil
    period&.locked?
  end

  # Only a pending adjustment in an unlocked period can be reviewed. The lock
  # resolves standalone adjustments by month too (PayrollAdjustment#review_period),
  # because approval materialises them into that month's payroll entry.
  def can_review?
    return false unless same_business?
    return false unless record.pending_review?
    return false if record.review_period_locked?

    # The single approval rule for the entire payroll system.
    Payroll::AdjustmentApproval.permitted?(reviewer: user, creator: record.created_by_id)
  end
end
