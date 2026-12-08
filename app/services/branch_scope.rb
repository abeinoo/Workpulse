# Resolver for "which branches can this user access through a permission?" —
# the branch-based parallel to EmployeeScope. Financial and operational records
# scoped by branch (expenses, custody, deposits, Daily Reconciliation, laundry,
# reports) resolve their visibility through here.
#
# A thin reader over OrganizationAccess::BranchAccess (2026-12-06), the single
# resolver: the permission's branch scope on the user's Permission Role decides
# (self → none, current_shift_branch → the user's applicable shift branch,
# selected_branches → the listed branches, all_branches / owner → every branch).
# There are no management assignments and no hierarchy default; missing or
# unknown scopes resolve to no branch.
class BranchScope
  # Refuses a scope VALUE where permissions are expected (the pre-2026-12-06
  # call shape) — see OrganizationAccess::BranchAccess.assert_permissions!.
  def self.assert_permissions!(permissions)
    OrganizationAccess::BranchAccess.assert_permissions!(permissions)
  end

  def initialize(user)
    @user = user
  end

  # The resolved grant (OrganizationAccess::BranchAccess::Grant) — check
  # #all? before treating the ids as a finite list: an all-branches grant also
  # covers business-level (branch-less) records.
  def grant(*permissions)
    OrganizationAccess::BranchAccess.for(@user, *permissions)
  end

  # Branch ids as an Array (an all-branches grant expands to every branch of
  # the business).
  def for_permissions(*permissions)
    OrganizationAccess::BranchAccess.branch_ids(@user, *permissions)
  end

  def for_permission(permission)
    for_permissions(permission)
  end

  # Whether `permissions` reach every branch (owner / All Branches) — decided
  # from the scope alone, without resolving a branch list.
  def all_branches?(*permissions)
    OrganizationAccess::BranchAccess.all_branches?(@user, *permissions)
  end
end
