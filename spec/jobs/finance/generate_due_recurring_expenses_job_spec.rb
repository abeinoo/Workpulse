require "rails_helper"

RSpec.describe Finance::GenerateDueRecurringExpensesJob, type: :job do
  let(:business) { create(:business) }
  let(:owner)    { create(:user, :owner, business: business) }
  let(:branch)   { create(:branch, business: business) }
  let(:category) { create(:expense_category, business: business) }

  def recurring(attrs = {})
    create(:recurring_expense, { business: business, expense_category: category, branch: branch,
                                 amount: 50, frequency: "monthly", created_by: owner }.merge(attrs))
  end

  it "generates one expense for a template due today" do
    rec = recurring(start_date: Date.current, next_run_on: Date.current)
    expect { described_class.new.perform }
      .to change { rec.generated_expenses.count }.by(1)
  end

  it "catches up multiple missed periods in one pass" do
    rec = recurring(start_date: 2.months.ago.to_date, next_run_on: 2.months.ago.to_date)
    described_class.new.perform
    # this month + the two missed months = 3
    expect(rec.generated_expenses.count).to eq(3)
    expect(rec.reload.next_run_on).to be > Date.current
    expect(rec.generated_expenses.pluck(:status).uniq).to eq(%w[pending_approval])
  end

  it "ignores inactive and not-yet-due templates" do
    recurring(active: false, next_run_on: Date.current)
    recurring(next_run_on: Date.current + 20)
    expect { described_class.new.perform }
      .not_to change { business.expenses.count }
  end

  it "isolates failures — one bad template does not block others" do
    good = recurring(next_run_on: Date.current)
    bad  = recurring(next_run_on: Date.current)
    allow(Finance::RecurringExpenseGenerator).to receive(:new).and_call_original
    allow(Finance::RecurringExpenseGenerator).to receive(:new).with(bad).and_raise(StandardError, "boom")

    expect { described_class.new.perform }.not_to raise_error
    expect(good.generated_expenses.count).to eq(1)
  end

  # BUG-082 — "due" is each business's own business day, not the server's
  # (UTC) calendar date. Fixed instants; every template is due on 2026-12-08.
  describe "per-business business day (BUG-082)" do
    let(:due_date) { Date.new(2026, 12, 8) }

    def business_in(timezone, start_hour)
      create(:business, timezone: timezone, business_day_start_hour: start_hour)
    end

    def template_for(biz)
      creator = create(:user, business: biz)
      create(:recurring_expense, business: biz, expense_category: create(:expense_category, business: biz),
                                 branch: create(:branch, business: biz),
                                 amount: 50, frequency: "monthly", created_by: creator,
                                 start_date: due_date, next_run_on: due_date)
    end

    it "does not generate early for a business whose business day has not reached the due date" do
      # 06:30 UTC on Dec 8 = 01:30 in New York → business day Dec 7 (rolls over at 06:00).
      new_york = template_for(business_in("America/New_York", 6))
      riyadh   = template_for(business_in("Asia/Riyadh", 6)) # 09:30 → business day Dec 8

      travel_to(Time.utc(2026, 12, 8, 6, 30)) { described_class.new.perform }

      expect(new_york.generated_expenses.count).to eq(0)
      expect(new_york.reload.next_run_on).to eq(due_date)
      expect(riyadh.generated_expenses.pluck(:expense_date)).to eq([ due_date ])
    end

    it "generates for a business whose business day is already the due date while UTC is still the day before" do
      # 22:00 UTC on Dec 7 = 01:00 on Dec 8 in Riyadh → business day Dec 8 (start hour 0).
      riyadh = template_for(business_in("Asia/Riyadh", 0))

      travel_to(Time.utc(2026, 12, 7, 22, 0)) { described_class.new.perform }

      expect(riyadh.generated_expenses.pluck(:expense_date)).to eq([ due_date ])
    end

    it "respects business_day_start_hour, not just the timezone" do
      # 06:30 UTC = 09:30 in Riyadh: before a 10:00 rollover the business day is still Dec 7.
      late_rollover = template_for(business_in("Asia/Riyadh", 10))

      travel_to(Time.utc(2026, 12, 8, 6, 30)) { described_class.new.perform }
      expect(late_rollover.generated_expenses.count).to eq(0)

      travel_to(Time.utc(2026, 12, 8, 7, 30)) { described_class.new.perform } # 10:30 → Dec 8
      expect(late_rollover.generated_expenses.pluck(:expense_date)).to eq([ due_date ])
    end

    it "stays idempotent across repeated runs (a retry generates nothing more)" do
      riyadh = template_for(business_in("Asia/Riyadh", 6))

      travel_to(Time.utc(2026, 12, 8, 6, 30)) do
        described_class.new.perform
        described_class.new.perform
      end

      expect(riyadh.generated_expenses.count).to eq(1)
      expect(riyadh.reload.next_run_on).to eq(Date.new(2027, 1, 8))
    end
  end
end
