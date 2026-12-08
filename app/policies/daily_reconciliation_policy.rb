class DailyReconciliationPolicy < ApplicationPolicy
  def index?                 = can?(:view_daily_reconciliation)
  def verify?                = can?(:verify_daily_reconciliation)
  def assign_depositor?      = can?(:verify_daily_reconciliation)
  # The DR-page "Transfer Deposit Responsibility" action: same authority as
  # assign_depositor?, only while the day's deposit is still outstanding.
  def transfer_deposit_responsibility? =
    assign_depositor? && !record.is_a?(Class) && record.deposit_responsibility_transferable?
  def create?                = can?(:create_till_session) || can?(:verify_daily_reconciliation)
  def leave_opening_float?         = can?(:close_till_session)
  def receive_opening_float?       = cashier_permission?
  def bulk_receive_opening_float?  = can?(:create_till_session) || can?(:verify_daily_reconciliation)
  def bulk_settle?                 = can?(:settle_remaining_deposit_balance)
  # "Receive Cash" destination of the bulk settlement — its own permission,
  # granted per role (never by default). Bulk only.
  def bulk_settle_cash?            = bulk_settle? && can?(:receive_shortage_settlement_cash)
  def export?                      = can?(:view_daily_reconciliation)
  def correct_opening_float?        = can?(:correct_opening_float)
  def update_opening_float_amounts? = can?(:correct_opening_float)
  def view_session_totals?                        = can?(:view_session_totals)
  # Index-page dashboard sections — independent of page access (index?), so a
  # role can open the DR list without seeing the aggregate dashboards.
  def view_reconciliation_workflow?               = can?(:view_reconciliation_workflow)
  def view_reconciliation_insights?               = can?(:view_reconciliation_insights)
  # Index/export listing history. Without it the listing is limited to the
  # last DailyReconciliation::INDEX_RECENT_BUSINESS_DAYS business days — show
  # and member actions are unaffected (they go through Scope, not this).
  # verify_daily_reconciliation (DR management) and view_deposit_verification
  # (bank matching, which is inherently historical — statements arrive late)
  # separate manager/finance roles from reception/cashier roles; owners pass
  # via can?.
  def view_full_reconciliation_history?           =
    can?(:verify_daily_reconciliation) || can?(:view_deposit_verification)
  def edit_session_totals?                        = can?(:edit_session_totals) && !record.is_a?(Class)
  def edit_day_close_amounts?                     = can?(:edit_day_close_amounts) && !record.is_a?(Class)
  def view_own_employee_reconciliation_summary?   = can?(:view_own_employee_reconciliation_summary)
  def view_all_employee_reconciliation_summary?   = can?(:view_all_employee_reconciliation_summary)
  def manage_sales_import?                          = can?(:manage_sales_import)
  def view_sales_transactions_verification?         = can?(:view_sales_transactions_verification)
  def view_pos_transaction_verification?            = can?(:view_sales_transactions_verification) && can?(:view_pos_import)

  def show?
    return true if can?(:view_daily_reconciliation)

    cashier_permission? && own_session?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      base  = scope.for_business(user.business)
      grant = BranchScope.new(user).grant(:view_daily_reconciliation)
      return base if grant.all?

      # The branches of the view_daily_reconciliation scope (none when the
      # permission is not held or its scope is unresolvable — previously an
      # unset scope listed every reconciliation of the business), plus the
      # user's OWN days: the reconciliations of the branch and dates their own
      # ShiftAssignment history covered. Resolved PER RECORD, against that record's
      # own business_date — never "today" — via an EXISTS correlated to the
      # same effective_from/effective_to bounds ShiftAssignment#active_on
      # uses. A DR index spans many historical business_dates at once, so a
      # single "current branch" can't answer "which of these dates were
      # mine": a temporary/date-bounded ShiftAssignment (e.g. a one-day
      # coverage assignment) that has since expired must still grant access
      # to the DR(s) on the date(s) it actually covered, at the branch it
      # actually covered — nothing more, nothing less.
      own_days = base.where(
        "EXISTS (SELECT 1 FROM shift_assignments sa " \
        "WHERE sa.user_id = :user_id AND sa.branch_id = daily_reconciliations.branch_id " \
        "AND sa.effective_from <= daily_reconciliations.business_date " \
        "AND (sa.effective_to IS NULL OR sa.effective_to >= daily_reconciliations.business_date))",
        user_id: user.id
      )
      # Mirrors #show?: the own-session days count only on the cashier path
      # (without view_daily_reconciliation); a holder of the permission keeps
      # its branch scope plus their own shift days.
      own = if user.can?(:view_daily_reconciliation)
              own_days
      else
              own_session_dr_ids.reduce(own_days) { |relation, ids| relation.or(base.where(id: ids)) }
      end
      grant.branch_ids.any? ? base.where(branch_id: grant.branch_ids).or(own) : own
    end

    private

    # The days the user takes part in, exactly as #own_session? defines them
    # (independent of any shift assignment): they hold or deposit the till,
    # a handover to them is pending, or they are on either side of a deposit
    # responsibility transfer. #show? still decides per record (cashier
    # permission + own session); this only lets the member actions find it.
    def own_session_dr_ids
      user_id = user.id
      [ TillSession.where("depositor_id = :u OR current_holder_id = :u", u: user_id).select(:daily_reconciliation_id),
        TillHandover.pending.where(to_user_id: user_id).select(:daily_reconciliation_id),
        DepositResponsibilityTransfer.where("from_user_id = :u OR to_user_id = :u", u: user_id).select(:daily_reconciliation_id) ]
    end
  end

  private

  def cashier_permission?
    can?(:create_till_session) || can?(:close_till_session) ||
      can?(:accept_till_handover) || can?(:create_till_deposit)
  end

  def own_session?
    return true if record.waiting_for_opening? && cashier_at_branch?

    session = record.till_session
    return false unless session

    session.current_holder_id == user.id ||
      session.depositor_id == user.id ||
      record.till_handovers.pending.exists?(to_user_id: user.id) ||
      # Either side of a deposit responsibility transfer on this day — the
      # recipient must reach the page to answer it, and both the depositor who
      # handed it on and a recipient who declined must still see the outcome.
      involved_in_deposit_transfer?
  end

  def involved_in_deposit_transfer?
    transfers = record.deposit_responsibility_transfers
    transfers.where(from_user_id: user.id).or(transfers.where(to_user_id: user.id)).exists?
  end

  # Uses record.business_date, not today — record here is the (possibly
  # next-day/prepared) DR being checked, and the assignment that matters is
  # whichever one covers ITS date, not necessarily today's.
  def cashier_at_branch?
    user.shift_assignments.active_on(record.business_date).exists?(branch_id: record.branch_id)
  end
end
