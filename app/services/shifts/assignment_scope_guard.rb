module Shifts
  # The actor's scope rules for creating a ShiftAssignment, shared by the web
  # form (ShiftAssignmentsController) and the API (Shifts::Assigner with an
  # actor). The authority is the actor's shift-assignment branch grant,
  # most-specific first: assign_shifts → view_shifts → view_employees. The first
  # held permission decides, with its own scope (OrganizationAccess::BranchAccess).
  #
  # The guard reads only; it never writes. #permit? adds the refusal to the
  # candidate's errors (:base, one error per rule) and returns false. The
  # caller must have already checked that every id belongs to the actor's
  # business (Shifts::Assigner; the web's resource check).
  #
  #   regular   — the branch must be in the grant, and the employee must be in
  #               the regular pool and available (Shifts::AssignmentEligibility).
  #   floating  — only an All Branches grant; the employee as for regular.
  #   temporary — the target must be an active branch other than the actor's
  #               own branches (where they work and, below All Branches, their
  #               grant).
  class AssignmentScopeGuard
    GRANT_PERMISSIONS = %i[assign_shifts view_shifts view_employees].freeze

    attr_reader :actor

    def initialize(actor:)
      @actor = actor
    end

    def permit?(assignment)
      employee_available?(assignment) && branch_in_scope?(assignment) &&
        coverage_branch_allowed?(assignment) && floating_allowed?(assignment)
    end

    def grant
      @grant ||= actor.branch_access(*GRANT_PERMISSIONS)
    end

    def floating_assigner? = grant.all?

    def eligibility
      @eligibility ||= AssignmentEligibility.new(business: actor.business)
    end

    def scoped_employees
      EmployeeScope.new(actor).for_permissions(*GRANT_PERMISSIONS).active
    end

    # Who a regular (or floating) assignment may be created for, before
    # eligibility. Employees without an active assignment belong to no branch,
    # and employees transferring in are still assigned elsewhere, so a branch
    # scope would hide exactly the people a manager needs. The pool is
    # therefore the business's active employees, and eligibility narrows it.
    # The branch itself must still be in scope (#branch_in_scope?). An actor
    # whose scope reaches no branch (self, or unresolvable) stays limited to
    # their scoped employees.
    def regular_employee_pool
      return scoped_employees unless grant.all? || grant.branch_ids.any?

      actor.business.users.active.where.not(id: actor.id)
    end

    # Never a coverage target: the actor's own branches.
    def coverage_target_branches
      own_branch_ids = BranchMembership.current_branch_ids(actor)
      own_branch_ids += grant.branch_ids unless grant.all?
      Branch.for_business(actor.business).active.where.not(id: own_branch_ids.uniq)
    end

    private

    def employee_available?(assignment)
      return true unless assignment.regular? || assignment.floating?
      return true if assignment.user_id.blank? # the model reports the missing employee
      return true if eligibility.eligible_users(regular_employee_pool).exists?(id: assignment.user_id)

      assignment.errors.add(:base, :employee_not_available_for_assignment, count: eligibility.window_days)
      false
    end

    def branch_in_scope?(assignment)
      return true unless assignment.regular?
      return true if assignment.branch_id.blank? # the model reports the missing branch
      return true if grant.includes?(assignment.branch_id.to_i)

      assignment.errors.add(:base, :branch_not_in_scope)
      false
    end

    def coverage_branch_allowed?(assignment)
      return true unless assignment.temporary_coverage?
      return true if assignment.branch_id.blank? # the model reports the missing branch
      return true if coverage_target_branches.exists?(id: assignment.branch_id)

      assignment.errors.add(:base, :coverage_branch_not_allowed)
      false
    end

    def floating_allowed?(assignment)
      return true unless assignment.floating?
      return true if floating_assigner?

      assignment.errors.add(:base, :floating_not_allowed)
      false
    end
  end
end
