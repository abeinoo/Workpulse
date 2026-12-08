# Single source of truth for "which branch(es) does an employee belong to?".
#
# Branch membership is derived EXCLUSIVELY from active ShiftAssignments — there is
# no separate membership table. (Who may see an employee is decided by the
# viewer's Permission Role branch scopes — OrganizationAccess::BranchAccess —
# never by a management assignment on the branch.)
#
# Current-day screens use #current_branch_ids / #current_member_ids (active today).
# Payroll and historical reports must use the period-aware ShiftAssignment helpers
# (ShiftAssignment.branch_ids_for_users / branch_names_by_user) with the report's
# date window — never the current-day helpers here.
module BranchMembership
  module_function

  # Branch ids the user is currently assigned to (active today). nil branch_ids
  # (unassigned shifts) contribute no membership and are stripped.
  def current_branch_ids(user)
    ShiftAssignment.current.where(user_id: user.id).distinct.pluck(:branch_id).compact
  end

  # Chainable subquery of user_ids currently assigned to any of `branch_ids`.
  # Returns a relation so callers can use it as a WHERE IN subquery without
  # loading ids into memory.
  def current_member_ids(branch_ids)
    ShiftAssignment.user_ids_for_branches(branch_ids)
  end

  # Every shift assignment the user has ever held at a branch — past, current
  # and future, ended or not, regular or temporary coverage — as plain data:
  # [{ branch_id:, effective_from:, effective_to: }] (effective_to nil = open),
  # ordered by branch, then start date. Branch-less (floating) assignments are
  # skipped. Read-only, no business filtering (callers intersect with their
  # own business). Used ONLY by the legacy branch-scope report
  # (OrganizationAccess::LegacyBranchScopeMigration) to reproduce the retired
  # "own shift days" reconciliation rule, which matched branch AND date.
  def assignment_branch_history(user)
    ShiftAssignment.where(user_id: user.id).where.not(branch_id: nil)
                   .order(:branch_id, :effective_from, :id)
                   .pluck(:branch_id, :effective_from, :effective_to)
                   .map { |branch_id, from, to| { branch_id: branch_id, effective_from: from, effective_to: to } }
  end

  # True when the branch still has an assignment in effect on or after `on` —
  # current or upcoming, i.e. not ended before `on` (effective_to is inclusive).
  # An ended assignment is history and does not count.
  def effective_assignments_at?(branch_id, on:)
    ShiftAssignment.where(branch_id: branch_id)
                   .where("effective_to IS NULL OR effective_to >= ?", on)
                   .exists?
  end
end
