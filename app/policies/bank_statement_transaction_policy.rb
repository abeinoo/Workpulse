class BankStatementTransactionPolicy < ApplicationPolicy
  def show?    = can?(:view_deposit_verification) && same_business?
  # A line of a soft-deleted statement is kept for audit history only: it can
  # no longer be matched or ignored. Unmatch stays available so a link left
  # on it (before deletion released matches) can still be removed.
  def match?   = can?(:manual_match_deposits) && same_business? && active_statement?
  def unmatch? = can?(:manual_match_deposits) && same_business?
  def ignore?  = can?(:manual_match_deposits) && same_business? && active_statement?
  def unignore? = can?(:manual_match_deposits) && same_business? && active_statement?

  # Collection gate for Deposit Verification's bulk ignore (record is the
  # class). Each selected transaction is then re-checked by
  # Finance::BankStatements::BulkIgnorer and the policy scope.
  def bulk_ignore? = can?(:manual_match_deposits)

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user.can?(:view_deposit_verification)

      base  = scope.for_business(user.business)
      grant = BranchScope.new(user).grant(:view_deposit_verification)
      return base if grant.all?

      # Transactions inherit branch visibility from their parent statement.
      # Business-wide statements (branch_id: nil) are visible to all branch-
      # scoped users; branch-specific statements are filtered by scope.
      base.joins(:bank_statement).where(bank_statements: { branch_id: [ nil, *grant.branch_ids ] })
    end
  end

  private

  def active_statement?
    !record.bank_statement.deleted?
  end

  def same_business?
    record.respond_to?(:business_id) && record.business_id == user.business_id
  end
end
