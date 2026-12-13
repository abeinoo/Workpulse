require "rails_helper"

# A finalized or paid period's money is frozen at the model layer
# (PayrollEntry::FROZEN_WHILE_LOCKED, PayrollLineItem#period_not_locked), so a
# caller that skips the payroll services' own lock checks (console, a job, a
# direct service call) still cannot change it.
RSpec.describe "Payroll locked-period backstop" do
  let(:business) { create(:business) }
  let(:period)   { create(:payroll_period, :under_review, business: business) }
  let(:entry) do
    create(:payroll_entry, payroll_period: period, base_salary: 5_000, net_salary: 5_000, notes: "original",
                           user: create(:user, business: business))
  end
  let!(:item) { create(:payroll_line_item, :late_penalty, payroll_entry: entry, amount: -50) }

  it "checks the same statuses PayrollPeriod#locked? treats as locked" do
    locked = PayrollPeriod::STATUSES.select { |status| PayrollPeriod.new(status: status).locked? }

    expect(PayrollPeriod::LOCKED_STATUSES).to match_array(locked)
  end

  context "while the period is open" do
    it "lets line items and entry money change" do
      expect(entry.payroll_line_items.create(item_type: "cash_incentive", amount: 100)).to be_persisted
      expect(item.update(amount: -60)).to be true
      expect(entry.update(net_salary: 4_940)).to be true
      expect(item.destroy).to be_truthy
    end
  end

  %i[finalized paid].each do |status|
    context "once the period is #{status}" do
      before { lock_payroll_period!(period, status) }

      it "refuses a new line item" do
        new_item = entry.payroll_line_items.create(item_type: "cash_incentive", amount: 100, review_status: "approved")

        expect(new_item).not_to be_persisted
        expect(new_item.errors.details[:base]).to include(error: :period_locked)
      end

      it "refuses changing or removing a line item" do
        stored = item.reload.attributes

        expect(item.update(amount: -1)).to be false
        expect(item.reload.update(review_status: "rejected")).to be false
        expect { item.reload.destroy! }.to raise_error(ActiveRecord::RecordNotDestroyed)
        expect(item.reload.attributes).to eq(stored)
      end

      it "refuses moving a line item to an open entry" do
        open_entry = create(:payroll_entry, payroll_period: create(:payroll_period, business: business, period_month: 1),
                                            user: entry.user)

        expect(item.update(payroll_entry: open_entry)).to be false
      end

      it "refuses any change to the entry's money" do
        expect(entry.update(net_salary: 9_999)).to be false
        expect(entry.update(total_bonuses: 1)).to be false
        expect(entry.update(base_salary: 1)).to be false
        expect(entry.errors.details[:base]).to include(error: :period_locked)
        expect(entry.reload).to have_attributes(net_salary: 5_000, base_salary: 5_000)
      end

      it "refuses moving the entry out of the locked period" do
        open_period = create(:payroll_period, business: business, period_month: 1)

        expect(entry.update(payroll_period: open_period)).to be false
      end

      it "makes a direct AdjustmentApplier call with an approved adjustment fail and change nothing" do
        adjustment = create(:payroll_adjustment, :cash_incentive, business: business, user: entry.user,
                                                 period_month: period.period_month, period_year: period.period_year,
                                                 created_by: create(:user, business: business))
        adjustment.update_columns(payroll_period_id: period.id, review_status: "approved")

        result = Payroll::AdjustmentApplier.call(adjustment: adjustment)

        expect(result).not_to be_success
        expect(PayrollLineItem.where(source_type: "PayrollAdjustment", source_id: adjustment.id)).to be_empty
        expect(entry.reload.net_salary).to eq(5_000)
      end
    end
  end
end
