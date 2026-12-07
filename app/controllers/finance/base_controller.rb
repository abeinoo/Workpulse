class Finance::BaseController < ApplicationController
  before_action :authenticate_user!
  before_action :require_finance_access!

  private

  # Any finance permission grants entry to the module; individual actions are
  # still gated by their Pundit policies.
  FINANCE_PERMISSIONS = %i[
    view_finance_dashboard
    view_expenses create_expenses edit_expenses approve_expenses record_expense_payments
    manage_expense_categories manage_expense_types manage_expense_tags manage_recurring_expenses
    manage_payment_methods
    view_employee_balances manage_employee_balances create_balance_requests approve_balance_requests
    view_expense_reports
    create_till_session view_daily_reconciliation view_session_totals
    close_till_session accept_till_handover create_till_deposit
    verify_daily_reconciliation edit_session_totals void_till_handover void_till_deposit
    settle_remaining_deposit_balance
    view_deposit_verification import_bank_statement verify_deposits manual_match_deposits delete_import
    view_pos_import manage_pos_import
  ].freeze

  def require_finance_access!
    return if FINANCE_PERMISSIONS.any? { |p| current_user.can?(p) }

    redirect_to root_path, alert: t("flash.not_authorized")
  end

  def bypass_balance_account_requirement?
    current_user.owner? || current_user.can?(:manage_employee_balances)
  end
  helper_method :bypass_balance_account_requirement?

  def current_user_has_balance_account?
    CustodyAccount.exists?(business: current_user.business, user: current_user, active: true)
  end
  helper_method :current_user_has_balance_account?

  def require_balance_account!
    return if bypass_balance_account_requirement?
    return if current_user_has_balance_account?

    redirect_to finance_custody_accounts_path,
                alert: t("finance.common.no_balance_account")
  end

  # The current user's single active balance account, memoized.
  def current_user_balance_account
    @current_user_balance_account ||=
      CustodyAccount.where(business: current_user.business, user: current_user, active: true).first
  end

  # Auto-assign branch from the user's balance account when:
  #   - user is not an owner/manage_employee_balances (they use the manual dropdown)
  #   - the record doesn't already have a branch set
  #   - the balance account has a branch
  def auto_assign_branch_from_balance_account(record)
    return if bypass_balance_account_requirement?
    return if record.branch_id.present?

    account = current_user_balance_account
    return unless account&.branch_id?

    record.branch_id = account.branch_id
  end

  # Returns true when the branch selector should be hidden:
  #   - balance account exists and has a branch (branch is auto-assigned)
  def hide_branch_selector?
    return false if bypass_balance_account_requirement?

    account = current_user_balance_account
    return true unless account  # no account → hide (creation blocked separately)

    account.branch_id?  # account has branch → hide (auto-assigned); no branch → show
  end

  # The permissions whose branch scope decides the branch pickers of the
  # Finance overview pages (dashboard, reports), most-specific first.
  # Kept identical to Finance::DashboardFilters::OVERVIEW_PERMISSIONS (Reporting
  # may not be named from here) — pinned by spec/services/finance/dashboard_filters_spec.rb.
  FINANCE_OVERVIEW_PERMISSIONS = %i[view_expenses view_employee_balances view_deposit_verification
                                    view_daily_reconciliation].freeze

  # Active branches the current user may pick / filter by — the branch scope
  # of `permissions` (the page's own permission; the first held one decides,
  # with its own scope — OrganizationAccess::BranchAccess). All Branches and
  # the owner: every active branch; an unresolvable scope: none.
  def assignable_branches(*permissions)
    permissions = FINANCE_OVERVIEW_PERMISSIONS if permissions.empty?
    grant    = current_user.branch_access(*permissions)
    branches = current_user.business.branches.active.order(:name)
    grant.all? ? branches : branches.where(id: grant.branch_ids)
  end
  helper_method :assignable_branches

  # ── Expense-specific branch scope ─────────────────────────────────────────
  # Separate from the balance-account logic; driven by the user's permission
  # scope for create_expenses rather than their custody account.

  #   all_branches / owner  → selector with every active branch + shared section
  #   selected_branches     → selector with the selected (active) branches
  #   current_shift_branch  → no selector; the branch is the current shift branch
  #   self / unresolvable   → no selector; auto-assigned from the current shift
  #                           branch, which the policy then refuses (no branch scope)
  def expense_branch_grant
    @expense_branch_grant ||= current_user.branch_access(:create_expenses)
  end

  def hide_expense_branch_selector?
    !(expense_branch_grant.all? || expense_branch_grant.selected_branches?)
  end

  def show_shared_expense_section?
    expense_branch_grant.all?
  end

  def assignable_expense_branches
    return [] if hide_expense_branch_selector?

    branches = current_user.business.branches.active.order(:name)
    expense_branch_grant.all? ? branches : branches.where(id: expense_branch_grant.branch_ids)
  end

  # Auto-set branch on an expense from the user's current shift branch (the
  # Current Shift Branch definition: business day, active branch of their own
  # business). Only runs for users who don't see the selector.
  def auto_assign_expense_branch(expense)
    return unless hide_expense_branch_selector?
    return if expense.branch_id.present?

    expense.branch_id = OrganizationAccess::BranchAccess.current_shift_branch(current_user)&.id
  end
end
