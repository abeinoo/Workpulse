require "rails_helper"

RSpec.describe Payroll::ReviewAdjustmentCreator do
  let(:business) { create(:business) }
  let(:actor)    { create(:user, :accountant, business: business) }
  let(:period)   { create(:payroll_period, :under_review, business: business) }
  let(:entry) do
    create(:payroll_entry, payroll_period: period, base_salary: 5_000, net_salary: 5_000,
                           user: create(:user, business: business))
  end
  let(:attributes) { { adjustment_type: "cash_incentive", amount: BigDecimal("250.75"), reason: "Target" } }

  def call(entry_id: entry.id, by: actor, attrs: attributes)
    described_class.call(actor: by, entry_id: entry_id, attributes: attrs)
  end

  def written_state
    { adjustments: PayrollAdjustment.count, line_items: PayrollLineItem.count, audit: PayrollAuditLog.count,
      net: entry.reload.net_salary }
  end

  it "writes a pending adjustment, its pending line item and the audit row; net salary waits for approval" do
    result = call

    expect(result).to be_ok
    expect(result.record).to have_attributes(review_status: "pending_review", created_by_id: actor.id,
                                             amount: BigDecimal("250.75"), payroll_period_id: period.id)
    expect(PayrollLineItem.find_by!(source_type: "PayrollAdjustment", source_id: result.record.id))
      .to have_attributes(review_status: "pending_review", amount: BigDecimal("250.75"))
    expect(PayrollAuditLog.where(action_type: "adjustment_added", actor_id: actor.id).count).to eq(1)
    expect(entry.reload.net_salary).to eq(5_000)
  end

  it "never creates an approved adjustment, even when asked or for the owner" do
    owner = create(:user, :owner, business: business)

    result = call(by: owner, attrs: attributes.merge(review_status: "approved", approved_by_id: owner.id))

    expect(result.record).to have_attributes(review_status: "pending_review", approved_by_id: nil)
  end

  %i[finalized paid].each do |status|
    it "refuses a #{status} period and writes nothing" do
      entry
      lock_payroll_period!(period, status)

      expect { expect(call).not_to be_ok }.not_to change { written_state }
    end
  end

  it "writes nothing when the audit row fails" do
    allow(PayrollAuditLog).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(PayrollAuditLog.new))

    expect { expect(call).not_to be_ok }.not_to change { written_state }
  end

  it "does not reach another business's entry" do
    outsider = create(:user, :accountant, business: create(:business))

    expect { call(by: outsider) }.to raise_error(ActiveRecord::RecordNotFound)
  end
end
