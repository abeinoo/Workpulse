require "rails_helper"

# /api/v1/adjustments writes — create (always Pending, P2-5 scope), bulk create,
# correction of approved adjustments, removal of pending ones.
RSpec.describe "API v1 — standalone adjustment writes", type: :request do
  let(:business) { create(:business) }
  let(:branch_a) { create(:branch, business: business) }
  let(:branch_b) { create(:branch, business: business) }
  let(:today)    { BusinessDay.current(context: business) }
  let!(:period)  { create(:payroll_period, business: business, status: "draft", period_month: today.month, period_year: today.year) }

  def member_of(branch)
    create(:user, business: business).tap do |user|
      create(:shift_assignment, user: user, branch: branch, shift: create(:shift, :fixed_time, business: business),
                                effective_from: today - 30)
    end
  end

  let(:inside)  { member_of(branch_a) }
  let(:outside) { member_of(branch_b) }
  let(:manager) do
    api_user_with(business, :view_adjustments, :manage_adjustments).tap { |user| manage_branch!(user, branch_a) }
  end

  def payload(user, **over)
    { adjustment: { user_id: user.id, adjustment_type: "cash_incentive", amount: "150.25", reason: "Target met",
                    period_month: today.month, period_year: today.year }.merge(over) }
  end

  describe "POST /api/v1/adjustments" do
    it "creates a Pending adjustment for an employee inside the scope" do
      sign_in manager
      expect { post "/api/v1/adjustments", params: payload(inside), as: :json }.to change(PayrollAdjustment, :count).by(1)

      expect_standard_success(:created)
      expect(api_data).to include("review_status" => "pending_review", "amount" => "150.25", "created_by_id" => manager.id)
    end

    it "refuses an employee outside the scope and writes nothing (P2-5)" do
      sign_in manager
      expect { post "/api/v1/adjustments", params: payload(outside), as: :json }.not_to change(PayrollAdjustment, :count)
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "keeps an owner-created adjustment Pending (D-2)" do
      owner = create(:user, :owner, business: business)
      sign_in owner
      post "/api/v1/adjustments", params: payload(outside), as: :json

      expect_standard_success(:created)
      expect(api_data).to include("review_status" => "pending_review", "approved_by_id" => nil)
    end

    it "answers invalid input with 422" do
      sign_in manager
      post "/api/v1/adjustments", params: payload(inside, amount: "0"), as: :json
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "POST /api/v1/adjustments/bulk" do
    def rows(*users) = users.map { |u| { user_id: u.id, adjustment_type: "cash_incentive", amount: "10", reason: "Bulk" } }

    it "creates every row or none" do
      sign_in manager
      expect {
        post "/api/v1/adjustments/bulk", params: { period_month: today.month, period_year: today.year, rows: rows(inside, inside) }, as: :json
      }.to change(PayrollAdjustment, :count).by(2)
      expect_standard_success(:created)

      expect {
        post "/api/v1/adjustments/bulk", params: { period_month: today.month, period_year: today.year, rows: rows(inside, outside) }, as: :json
      }.not_to change(PayrollAdjustment, :count)
      expect_standard_error(:unprocessable_content, code: "validation_failed")
      expect(api_json.dig("error", "details").map { _1["field"] }).to include("rows.1")
    end

    it "answers a malformed body with 400" do
      sign_in manager
      post "/api/v1/adjustments/bulk", params: { period_month: 13, period_year: today.year, rows: rows(inside) }, as: :json
      expect_standard_error(:bad_request, code: "bad_request")
    end
  end

  describe "PATCH /api/v1/adjustments/:id" do
    let(:approved) do
      create(:payroll_adjustment, :cash_incentive, payroll_period: period, business: business, user: inside,
                                                   created_by: manager, review_status: :approved)
    end

    it "lets a holder of edit_approved_adjustments correct an approved adjustment" do
      editor = api_user_with(business, :view_adjustments, :manage_adjustments, :edit_approved_adjustments,
                             scopes: { "view_adjustments" => "all_branches", "manage_adjustments" => "all_branches" })
      sign_in editor

      patch "/api/v1/adjustments/#{approved.id}", params: { adjustment: { amount: "600" } }, as: :json

      expect_standard_success
      expect(approved.reload.amount).to eq(BigDecimal("600"))
    end

    it "is refused without edit_approved_adjustments" do
      sign_in manager
      patch "/api/v1/adjustments/#{approved.id}", params: { adjustment: { amount: "600" } }, as: :json
      expect(response).to have_http_status(:forbidden)
      expect(approved.reload.amount).to eq(BigDecimal("500"))
    end
  end

  describe "DELETE /api/v1/adjustments/:id" do
    it "removes a pending adjustment and refuses an approved one" do
      pending  = create(:payroll_adjustment, :cash_incentive, payroll_period: period, business: business, user: inside,
                                                              created_by: manager)
      approved = create(:payroll_adjustment, :cash_incentive, payroll_period: period, business: business, user: inside,
                                                              created_by: manager, review_status: :approved)
      sign_in create(:user, :owner, business: business)

      delete "/api/v1/adjustments/#{pending.id}", as: :json
      expect_standard_success
      expect(PayrollAdjustment.exists?(pending.id)).to be(false)

      delete "/api/v1/adjustments/#{approved.id}", as: :json
      expect(response).to have_http_status(:forbidden)
      expect(PayrollAdjustment.exists?(approved.id)).to be(true)
    end
  end
end
