require "rails_helper"

# Payroll adjustments created by the business owner follow the same rule as
# everyone else's, on every surface (web form, bulk form, API): they are created
# Pending, and only a DIFFERENT user holding approve_adjustments may approve
# them. The owner cannot approve an adjustment they created — single, bulk or
# through the policy used by the payroll-review screen.
RSpec.describe "Owner-created payroll adjustments", type: :request do
  let(:business) { create(:business) }
  let(:branch)   { create(:branch, business: business) }
  let(:shift)    { create(:shift, :fixed_time, business: business) }
  let(:owner)    { create(:user, :owner, business: business) }
  let(:approver) { create(:user, :accountant, business: business) }
  let(:employee) do
    create(:user, business: business).tap do |user|
      create(:shift_assignment, user: user, branch: branch, shift: shift)
    end
  end

  let!(:draft_period) { create(:payroll_period, business: business, status: "draft", period_month: 7, period_year: 2026) }

  def owner_adjustment
    create(:payroll_adjustment, :cash_incentive, business: business, user: employee, created_by: owner,
                                                 review_status: "pending_review", period_month: 7, period_year: 2026)
  end

  describe "creation" do
    before { sign_in owner }

    it "is Pending from the standalone web form" do
      post "/adjustments", params: { payroll_adjustment: { user_id: employee.id, adjustment_type: "cash_incentive",
                                                           amount: "500", reason: "Target", period_key: "2026-7" } }

      expect(PayrollAdjustment.last).to have_attributes(created_by_id: owner.id, review_status: "pending_review",
                                                        approved_by_id: nil, reviewed_by_id: nil)
    end

    it "is Pending from the bulk web form" do
      post "/bulk_adjustments/new", params: {
        bulk_adjustment: { period_key: "2026-7",
                           rows: { "0" => { user_id: employee.id, adjustment_type: "cash_incentive",
                                            amount: "100", reason: "Bulk target" } } }
      }

      expect(PayrollAdjustment.last).to have_attributes(created_by_id: owner.id, review_status: "pending_review",
                                                        approved_by_id: nil)
    end
  end

  describe "approval" do
    it "refuses the owner approving their own adjustment and leaves it Pending" do
      adjustment = owner_adjustment
      sign_in owner

      patch "/adjustments/#{adjustment.id}/approve"

      expect(adjustment.reload).to have_attributes(review_status: "pending_review", approved_by_id: nil)
    end

    it "does not approve the owner's own adjustment in a bulk approval" do
      adjustment = owner_adjustment
      sign_in owner

      post "/adjustments/bulk_approve", params: { adjustment_ids: [ adjustment.id ] }

      expect(adjustment.reload).to have_attributes(review_status: "pending_review", approved_by_id: nil)
    end

    it "is refused by the policy every approval surface uses (web, bulk, payroll review)" do
      adjustment = owner_adjustment

      expect(PayrollAdjustmentPolicy.new(owner, adjustment).approve?).to be(false)
      expect(PayrollAdjustmentPolicy.new(owner, adjustment).reject?).to be(false)
      expect(Payroll::AdjustmentApproval.permitted?(reviewer: owner, creator: adjustment.created_by_id)).to be(false)
    end

    it "lets a different user with approve_adjustments approve it" do
      adjustment = owner_adjustment
      sign_in approver

      patch "/adjustments/#{adjustment.id}/approve"

      expect(adjustment.reload).to have_attributes(review_status: "approved", approved_by_id: approver.id,
                                                   created_by_id: owner.id)
    end

    it "still lets the owner approve an adjustment someone else created" do
      adjustment = create(:payroll_adjustment, :cash_incentive, business: business, user: employee,
                                                                created_by: approver, review_status: "pending_review",
                                                                period_month: 7, period_year: 2026)
      sign_in owner

      patch "/adjustments/#{adjustment.id}/approve"

      expect(adjustment.reload).to have_attributes(review_status: "approved", approved_by_id: owner.id)
    end
  end
end
