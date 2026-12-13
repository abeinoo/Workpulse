require "rails_helper"

# PATCH /api/v1/payroll_periods/:payroll_period_id/payroll_entries/:id
#
# - A finalized or paid period's entry is never modified (bonus or notes).
# - On an open period a bonus is a pending review-time adjustment
#   (Payroll::ReviewAdjustmentCreator, the web form's path): manage_adjustments
#   is required, it is audited, and it counts toward net salary only after a
#   different user approves it.
# - Amounts are exact decimals; a refused request writes nothing.
RSpec.describe "API v1 — payroll entry update", type: :request do
  let(:business)   { create(:business) }
  let(:branch)     { create(:branch, business: business) }
  let(:shift)      { create(:shift, :fixed_time, business: business) }
  let(:employee)   { create(:user, business: business) }
  let!(:accountant) { create(:user, :accountant, business: business) }
  let(:approver)   { create(:user, :accountant, business: business) }
  let(:period)     { create(:payroll_period, :under_review, business: business) }
  let!(:entry) do
    create(:payroll_entry, payroll_period: period, user: employee,
           base_salary: 5_000, net_salary: 5_000, total_bonuses: 0, total_deductions: 0, notes: "original")
  end

  before { create(:shift_assignment, user: employee, branch: branch, shift: shift) }

  def update_entry(payload)
    patch "/api/v1/payroll_periods/#{period.id}/payroll_entries/#{entry.id}",
          params: { payroll_entry: payload }, as: :json
  end

  # Everything a refused request must leave untouched.
  def written_state
    entry.reload
    { adjustments: PayrollAdjustment.count, line_items: PayrollLineItem.count, audit: PayrollAuditLog.count,
      net: entry.net_salary, bonuses: entry.total_bonuses, notes: entry.notes, updated_at: entry.updated_at }
  end

  describe "a locked period" do
    %i[finalized paid].each do |status|
      context "when #{status}" do
        before do
          lock_payroll_period!(period, status)
          sign_in accountant
        end

        it "refuses a bonus and writes nothing" do
          expect { update_entry(bonus_amount: "500") }.not_to change { written_state }
          expect_legacy_error(:unprocessable_content, message: "Cannot modify a #{status} payroll entry")
        end

        it "refuses a notes change and writes nothing" do
          expect { update_entry(notes: "changed") }.not_to change { written_state }
          expect_legacy_error(:unprocessable_content, message: "Cannot modify a #{status} payroll entry")
        end
      end
    end
  end

  describe "an open period" do
    before { sign_in accountant }

    it "records a bonus as a pending, audited review-time adjustment that does not change net salary yet" do
      update_entry(bonus_amount: "1234.56", bonus_description: "Quarter target")

      expect_legacy_success
      adjustment = PayrollAdjustment.sole
      expect(adjustment).to have_attributes(
        adjustment_type: "cash_incentive", amount: BigDecimal("1234.56"), reason: "Quarter target",
        review_status: "pending_review", payroll_period_id: period.id, user_id: employee.id,
        created_by_id: accountant.id, approved_by_id: nil
      )
      line_item = PayrollLineItem.find_by!(source_type: "PayrollAdjustment", source_id: adjustment.id)
      expect(line_item).to have_attributes(amount: BigDecimal("1234.56"), review_status: "pending_review")
      expect(entry.reload).to have_attributes(net_salary: 5_000, total_bonuses: 0)

      log = PayrollAuditLog.find_by!(action_type: "adjustment_added", payroll_period: period)
      expect(log.actor_id).to eq(accountant.id)
      expect(JSON.parse(log.metadata)).to include("adjustment_id" => adjustment.id, "user_id" => employee.id)
      expect(api_data["line_items"].map { |li| li["review_status"] }).to include("pending_review")
    end

    it "pays the exact amount once a different user approves it, and never through its creator" do
      update_entry(bonus_amount: 0.1)
      update_entry(bonus_amount: "0.2")
      adjustments = PayrollAdjustment.order(:id).to_a

      patch approve_payroll_period_payroll_adjustment_path(period, adjustments.first)
      expect(adjustments.first.reload).to be_pending_review # the creator cannot approve

      sign_in approver
      adjustments.each { |adjustment| patch approve_payroll_period_payroll_adjustment_path(period, adjustment) }

      expect(adjustments.map { |adjustment| adjustment.reload.review_status }).to all(eq("approved"))
      expect(entry.reload.total_bonuses).to eq(BigDecimal("0.3"))
      expect(entry.net_salary).to eq(BigDecimal("5000.3"))
    end

    it "keeps notes editable" do
      update_entry(notes: "checked")

      expect_legacy_success
      expect(entry.reload.notes).to eq("checked")
    end

    [ "abc", "0", "-5", "10.005", "1e20", "Infinity" ].each do |amount|
      it "refuses bonus_amount #{amount.inspect} and writes nothing" do
        expect { update_entry(bonus_amount: amount, notes: "changed") }.not_to change { written_state }
        expect_legacy_error(:unprocessable_content,
                            message: "bonus_amount must be a positive amount with at most 2 decimal places")
      end
    end

    it "writes nothing when any part of the change fails" do
      allow(PayrollAuditLog).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(PayrollAuditLog.new))

      expect { update_entry(bonus_amount: "500", notes: "changed") }.not_to change { written_state }
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "authorization" do
    it "requires manage_adjustments for a bonus (regenerate_payroll alone is not enough) and writes nothing" do
      sign_in api_user_with(business, :view_payroll, :regenerate_payroll,
                            scopes: { "view_payroll" => "all_branches", "regenerate_payroll" => "all_branches" })

      expect { update_entry(bonus_amount: "500") }.not_to change { written_state }
      expect_legacy_error(:forbidden)
    end

    it "refuses a user without regenerate_payroll" do
      sign_in api_user_with(business, :view_payroll, :view_adjustments, :manage_adjustments,
                            scopes: { "view_payroll" => "all_branches", "view_adjustments" => "all_branches",
                                      "manage_adjustments" => "all_branches" })

      expect { update_entry(bonus_amount: "500") }.not_to change { written_state }
      expect_legacy_error(:forbidden)
    end

    it "does not reveal another business's entry (404) and writes nothing" do
      sign_in create(:user, :accountant, business: create(:business))

      expect { update_entry(bonus_amount: "500", notes: "x") }.not_to change { written_state }
      expect_legacy_error(:not_found)
    end
  end
end
