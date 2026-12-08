class RemainingDepositBalancePolicy < ApplicationPolicy
  def index?        = can?(:settle_remaining_deposit_balance) || can?(:view_daily_reconciliation)
  def show?         = index?
  def bulk_settle?  = can?(:settle_remaining_deposit_balance)
  def settle?       = can?(:settle_remaining_deposit_balance) && record.open?
  def write_off?    = can?(:settle_remaining_deposit_balance) && record.open?
  def reassign?     = can?(:settle_remaining_deposit_balance) && record.open?

  class Scope < ApplicationPolicy::Scope
    def resolve
      # The branches of the first held permission's scope; none resolved means
      # none visible (previously an empty or unset scope showed every balance).
      filter_by_branch_scope(scope.for_business(user.business),
                             :settle_remaining_deposit_balance, :view_daily_reconciliation, own_column: nil)
    end
  end
end
