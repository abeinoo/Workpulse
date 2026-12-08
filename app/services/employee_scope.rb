# Single authoritative resolver for "which employees can this user access
# through a permission?"
#
# Branch membership is shift-driven: an employee belongs to a branch while they
# hold an active ShiftAssignment to it. It is Workforce data, read only through
# the OrganizationAccess::MembershipProvider contract.
#
# Which branches a user reaches is decided ONLY by the permission's branch
# scope on their Permission Role (OrganizationAccess::BranchAccess, 2026-12-06)
# — there are no management assignments and no implicit hierarchy default:
#
#   owner / all_branches  → every other user in the business (including
#                            employees without any branch, e.g. floating staff)
#   current_shift_branch   → employees currently assigned to the user's
#   selected_branches        current-shift branch / selected branches
#   self                   → only the user themselves
#   no permission / missing / retired / unknown scope → nobody
#
# Self is excluded from the branch scopes by design ("other employees I can
# see"); the policy layer always adds the user's own records back.
#
# Usage:
#   EmployeeScope.new(user).for_permissions(:manage_attendance, :view_attendance, :view_employees)
#   EmployeeScope.new(user).for_permission(:view_payroll)
#   EmployeeScope.new(user).includes?(other_user_id, :view_employees)
#
class EmployeeScope
  def initialize(user)
    @user = user
  end

  # The pickable / visible employees for a feature, permissions given
  # most-specific first: the first one the user holds decides, with its own
  # scope (OrganizationAccess::BranchAccess). Returns a chainable relation.
  def for_permissions(*permissions)
    for_grant(OrganizationAccess::BranchAccess.for(@user, *permissions))
  end

  def for_permission(permission)
    for_permissions(permission)
  end

  # Record-level guard: is `user_id` one of the employees `permissions` reach?
  def includes?(user_id, *permissions)
    for_permissions(*permissions).exists?(id: user_id)
  end

  # The employees a resolved grant reaches.
  def for_grant(grant)
    return business_wide if grant.all?
    return self_only if grant.self_scope?

    members_in(grant.branch_ids)
  end

  private

  def base
    @base ||= User.where(business: @user.business).where.not(id: @user.id)
  end

  def self_only
    User.where(id: @user.id)
  end

  def business_wide
    base
  end

  # Employees (excluding self) currently belonging to any of `branch_ids`. The
  # single membership primitive every branch scope is built on; the member ids
  # come from the OrganizationAccess::MembershipProvider contract as a subquery.
  def members_in(branch_ids)
    ids = Array(branch_ids).uniq
    return User.none unless ids.any?

    base.where(User.arel_table[:id].in(OrganizationAccess::MembershipProvider.current_member_ids(ids).arel))
  end
end
