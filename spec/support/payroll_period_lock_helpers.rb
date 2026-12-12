# A finalized or paid period's entries and line items cannot change
# (PayrollEntry::FROZEN_WHILE_LOCKED, PayrollLineItem#period_not_locked). Specs
# that need history inside a locked period build it the way production does:
# while the period is open, then lock it.
#
#   period = create(:payroll_period, business: business)   # open
#   create(:payroll_line_item, payroll_entry: entry, ...)
#   lock_payroll_period!(period, :finalized)
module PayrollPeriodLockHelpers
  def lock_payroll_period!(period, status = :finalized)
    raise ArgumentError, "#{status} is not a locked status" unless %w[finalized paid].include?(status.to_s)

    period.update_column(:status, status.to_s)
    period
  end
end

RSpec.configure { |config| config.include PayrollPeriodLockHelpers }
