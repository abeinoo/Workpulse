module Finance
  # Runs daily via Solid Queue. Generates pending expenses for every recurring
  # template that has come due, catching up multiple missed periods in one pass
  # (capped) so a downtime gap doesn't silently skip months. Each template is
  # isolated — a failure in one never blocks the others.
  #
  # "Due" is judged on each business's own business day
  # (BusinessDay.current: its timezone and business_day_start_hour), never the
  # server's calendar date — the job runs once for every business, whatever
  # its timezone (BUG-082). `on:` overrides the date for every business
  # (console / backfill use).
  class GenerateDueRecurringExpensesJob < ApplicationJob
    queue_as :background

    # Safety cap on catch-up iterations per template (e.g. ~2 years of monthly).
    MAX_CATCHUP = 24

    def perform(on: nil)
      Business.where(id: RecurringExpense.active.select(:business_id)).find_each do |business|
        today = on || BusinessDay.current(context: business)
        RecurringExpense.for_business(business).due_on(today).find_each do |recurring|
          generate_catchup(recurring, today)
        rescue StandardError => e
          Rails.logger.error "[RecurringExpense] Error for ##{recurring.id}: #{e.message}"
        end
      end
    end

    private

    def generate_catchup(recurring, on)
      MAX_CATCHUP.times do
        break unless recurring.active? &&
                     recurring.next_run_on <= on &&
                     !recurring.ended_on?(recurring.next_run_on)

        result = Finance::RecurringExpenseGenerator.new(recurring).call
        unless result.ok?
          Rails.logger.warn "[RecurringExpense] Stopped ##{recurring.id}: #{result.reason}"
          break
        end
        Rails.logger.info "[RecurringExpense] Generated #{result.expense.reference_number} from ##{recurring.id}"
        recurring.reload
      end
    end
  end
end
