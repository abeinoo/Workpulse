require "rails_helper"

# POST /api/v1/payroll_periods/:payroll_period_id/payroll_adjustments
#
# - Records a review-time adjustment exactly as the web form does
#   (Payroll::ReviewAdjustmentCreator): pending for everyone, owners included,
#   until a different user approves it; audited; written together with its
#   line item and the entry totals, or not at all.
# - Requires manage_adjustments; the employee must be inside the caller's
#   manage_adjustments employee scope (or be the caller). Anything else is a
#   generic 404 (other branches, other businesses) or 403 (no permission).
# - A finalized or paid period, a missing employee and an invalid amount,
#   type or reason are 422. A refused request writes nothing.
RSpec.describe "API v1 — payroll adjustment create", type: :request do
  let(:business)   { create(:business) }
  let(:branch_a)   { create(:branch, business: business) }
  let(:branch_b)   { create(:branch, business: business) }
  let(:shift)      { create(:shift, :fixed_time, business: business) }
  let(:employee_a) { create(:user, business: business) }
  let(:employee_b) { create(:user, business: business) }
  let(:owner)      { create(:user, :owner, business: business) }
  let(:accountant) { create(:user, :accountant, business: business) }
  let(:approver)   { create(:user, :accountant, business: business) }
  let(:period)     { create(:payroll_period, :under_review, business: business) }
  let!(:entry_a) do
    create(:payroll_entry, payroll_period: period, user: employee_a, base_salary: 5_000, net_salary: 5_000,
                           total_bonuses: 0, total_deductions: 0)
  end
  let!(:entry_b) do
    create(:payroll_entry, payroll_period: period, user: employee_b, base_salary: 4_000, net_salary: 4_000,
                           total_bonuses: 0, total_deductions: 0)
  end

  # view_draft_payroll: the period is still in review, which only draft viewers
  # and payroll-pipeline participants see (PayrollPeriodPolicy::Scope).
  let(:all_scopes) do
    { "view_payroll" => "all_branches", "view_draft_payroll" => "all_branches", "view_adjustments" => "all_branches",
      "manage_adjustments" => "all_branches" }
  end

  # Sees every payroll entry, but manages adjustments only in branch_a.
  let(:branch_a_manager) do
    api_user_with(business, :view_payroll, :view_draft_payroll, :view_adjustments, :manage_adjustments,
                  scopes: all_scopes.except("manage_adjustments"))
      .tap { |user| manage_branch!(user, branch_a, permissions: [ :manage_adjustments ]) }
  end

  before do
    create(:shift_assignment, user: employee_a, branch: branch_a, shift: shift)
    create(:shift_assignment, user: employee_b, branch: branch_b, shift: shift)
  end

  def create_adjustment(period_id: period.id, **overrides)
    payload = { user_id: employee_a.id, adjustment_type: "cash_incentive", amount: "250.75",
                reason: "Quarter target" }.merge(overrides).compact
    post "/api/v1/payroll_periods/#{period_id}/payroll_adjustments", params: { payroll_adjustment: payload },
                                                                     as: :json
  end

  # Everything a refused request must leave untouched.
  def written_state
    { adjustments: PayrollAdjustment.count, line_items: PayrollLineItem.count, audit: PayrollAuditLog.count,
      net_a: entry_a.reload.net_salary, net_b: entry_b.reload.net_salary }
  end

  def expect_recorded_pending(by:, user: employee_a, amount: BigDecimal("250.75"))
    expect_legacy_success(:created)
    adjustment = PayrollAdjustment.find(api_data["id"])
    expect(adjustment).to have_attributes(
      adjustment_type: "cash_incentive", amount: amount, reason: "Quarter target",
      review_status: "pending_review", approved_by_id: nil, created_by_id: by.id,
      user_id: user.id, business_id: business.id, payroll_period_id: period.id,
      period_month: period.period_month, period_year: period.period_year
    )
    expect(api_data).to include("review_status" => "pending_review", "user_id" => user.id, "created_by_id" => by.id)
    expect(PayrollLineItem.where(source_type: "PayrollAdjustment", source_id: adjustment.id).sole)
      .to have_attributes(amount: amount, review_status: "pending_review")
    log = PayrollAuditLog.where(action_type: "adjustment_added", payroll_period: period).sole
    expect(log.actor_id).to eq(by.id)
    expect(JSON.parse(log.metadata)).to include("adjustment_id" => adjustment.id, "user_id" => user.id)
    adjustment
  end

  describe "the owner" do
    before { sign_in owner }

    it "records a pending, audited adjustment (no 500) that does not change net salary yet" do
      expect { create_adjustment }.to change(PayrollAdjustment, :count).by(1)

      expect_recorded_pending(by: owner)
      expect(entry_a.reload.net_salary).to eq(5_000)
    end

    it "cannot approve their own adjustment; a different approver can, for the exact amount" do
      create_adjustment(amount: "0.1")
      adjustment = PayrollAdjustment.sole

      patch approve_payroll_period_payroll_adjustment_path(period, adjustment)
      expect(adjustment.reload).to be_pending_review

      sign_in approver
      patch approve_payroll_period_payroll_adjustment_path(period, adjustment)

      expect(adjustment.reload).to be_approved
      expect(entry_a.reload).to have_attributes(total_bonuses: BigDecimal("0.1"), net_salary: BigDecimal("5000.1"))
    end

    it "never creates an approved adjustment even when asked" do
      create_adjustment(review_status: "approved", approved_by_id: owner.id, created_by_id: approver.id)

      expect_recorded_pending(by: owner)
    end
  end

  describe "an authorized user" do
    it "with all-branches manage_adjustments records an adjustment for any employee" do
      user = api_user_with(business, :view_payroll, :view_draft_payroll, :view_adjustments, :manage_adjustments, scopes: all_scopes)
      sign_in user

      create_adjustment(user_id: employee_b.id)

      expect_recorded_pending(by: user, user: employee_b)
    end

    it "with manage_adjustments limited to a branch records one for an employee of that branch" do
      sign_in branch_a_manager

      create_adjustment

      expect_recorded_pending(by: branch_a_manager)
    end
  end

  describe "refusals (nothing written)" do
    it "does not reach an employee outside the caller's manage_adjustments branches (generic 404)" do
      sign_in branch_a_manager

      expect { create_adjustment(user_id: employee_b.id) }.not_to change { written_state }
      expect_legacy_error(:not_found)
    end

    it "does not reach another employee with a self-only manage_adjustments scope (404)" do
      sign_in api_user_with(business, :view_payroll, :view_draft_payroll, :view_adjustments, :manage_adjustments,
                            scopes: all_scopes.merge("manage_adjustments" => "self"))

      expect { create_adjustment }.not_to change { written_state }
      expect_legacy_error(:not_found)
    end

    it "does not reach anyone when the manage_adjustments scope is missing (404)" do
      sign_in api_user_with(business, :view_payroll, :view_draft_payroll, :view_adjustments, :manage_adjustments,
                            scopes: all_scopes.except("manage_adjustments"))

      expect { create_adjustment }.not_to change { written_state }
      expect_legacy_error(:not_found)
    end

    it "refuses a user without manage_adjustments (403)" do
      sign_in api_user_with(business, :view_payroll, :view_draft_payroll, :view_adjustments,
                            scopes: all_scopes.except("manage_adjustments"))

      expect { create_adjustment }.not_to change { written_state }
      expect_legacy_error(:forbidden)
    end

    it "refuses a plain employee, even for their own entry" do
      sign_in employee_a

      expect { create_adjustment }.not_to change { written_state }
      expect(response.status).to be_in([ 403, 404 ])
    end

    %i[finalized paid].each do |status|
      it "refuses a #{status} period, the owner included (422)" do
        lock_payroll_period!(period, status)
        sign_in owner

        expect { create_adjustment }.not_to change { written_state }
        expect_legacy_error(:unprocessable_content, message: I18n.t("adjustments.errors.period_processed"))
      end
    end

    it "refuses a missing user_id (422)" do
      sign_in owner

      expect { create_adjustment(user_id: nil) }.not_to change { written_state }
      expect_legacy_error(:unprocessable_content, message: "user_id is required")
    end

    it "does not reach an employee with no entry in this period (404)" do
      sign_in owner

      expect { create_adjustment(user_id: create(:user, business: business).id) }.not_to change { written_state }
      expect_legacy_error(:not_found)
    end

    [ "abc", "0", "-5", "10.005", "1e20", "Infinity", "" ].each do |amount|
      it "refuses amount #{amount.inspect} (422)" do
        sign_in owner

        expect { create_adjustment(amount: amount) }.not_to change { written_state }
        expect_legacy_error(:unprocessable_content,
                            message: "amount must be a positive amount with at most 2 decimal places")
      end
    end

    it "refuses an unknown adjustment type (422)" do
      sign_in owner

      expect { create_adjustment(adjustment_type: "salary_override") }.not_to change { written_state }
      expect_legacy_error(:unprocessable_content,
                          message: "adjustment_type must be one of: cash_incentive, commission, penalty, manual_deduction")
    end

    it "refuses a missing reason (422)" do
      sign_in owner

      expect { create_adjustment(reason: "") }.not_to change { written_state }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "writes nothing when any part of the write fails" do
      sign_in owner
      allow(PayrollAuditLog).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(PayrollAuditLog.new))

      expect { create_adjustment }.not_to change { written_state }
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "tenant isolation" do
    let(:other_business) { create(:business) }
    let(:other_owner)    { create(:user, :owner, business: other_business) }

    it "does not reveal this business's period to another business's owner (404)" do
      sign_in other_owner

      expect { create_adjustment }.not_to change { written_state }
      expect_legacy_error(:not_found)
    end

    it "does not reach another business's employee from an own period (404)" do
      sign_in owner
      foreign_employee = create(:user, business: other_business)
      create(:payroll_entry, payroll_period: create(:payroll_period, :under_review, business: other_business),
                             user: foreign_employee)

      expect { create_adjustment(user_id: foreign_employee.id) }.not_to change { written_state }
      expect_legacy_error(:not_found)
    end
  end
end
