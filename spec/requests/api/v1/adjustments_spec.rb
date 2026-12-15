require "rails_helper"

# /api/v1/adjustments — standalone payroll adjustments: list, show and review
# through Adjustments::BulkReview.
RSpec.describe "API v1 — standalone adjustments", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let(:approver) { create(:user, :accountant, business: business) }
  let(:manager)  { create(:user, :branch_manager, business: business) }
  let(:employee) { create(:user, business: business) }
  let(:period)   { create(:payroll_period, business: business, status: "draft") }

  def adjustment(creator: manager, status: :pending_review, user: employee, biz: business, on: period)
    create(:payroll_adjustment, :cash_incentive, payroll_period: on, business: biz, user: user,
                                                 created_by: creator, review_status: status)
  end

  describe "GET /api/v1/adjustments" do
    it "lists the reviewer's adjustments, newest first, with decimal-string amounts" do
      older = adjustment
      newer = adjustment
      sign_in owner

      get "/api/v1/adjustments", as: :json

      expect_standard_success
      expect(api_data.map { _1["id"] }).to eq([ newer.id, older.id ])
      expect(api_data.first).to include("amount" => "500.0", "review_status" => "pending_review", "positive" => true,
                                        "employee" => { "id" => employee.id, "full_name" => employee.full_name })
    end

    it "shows an employee only their own approved adjustments" do
      mine_pending  = adjustment(user: employee)
      mine_approved = adjustment(user: employee, status: :approved)
      adjustment(user: create(:user, business: business), status: :approved)
      sign_in employee

      get "/api/v1/adjustments", as: :json

      expect(api_data.map { _1["id"] }).to eq([ mine_approved.id ])
      expect(api_data.map { _1["id"] }).not_to include(mine_pending.id)
    end

    it "filters by status and refuses malformed filters with 400" do
      pending  = adjustment
      adjustment(status: :approved)
      sign_in owner

      get "/api/v1/adjustments", params: { status: "pending_review" }
      expect(api_data.map { _1["id"] }).to eq([ pending.id ])

      get "/api/v1/adjustments", params: { status: "maybe" }
      expect_standard_error(:bad_request, code: "bad_request")

      get "/api/v1/adjustments", params: { from: "last week" }
      expect(response).to have_http_status(:bad_request)
    end
  end

  describe "review" do
    it "approves a pending adjustment by a different approver" do
      pending = adjustment
      sign_in approver

      patch "/api/v1/adjustments/#{pending.id}/approve", as: :json

      expect_standard_success
      expect(api_data).to include("review_status" => "approved", "approved_by_id" => approver.id)
    end

    it "rejects with review notes" do
      pending = adjustment
      sign_in approver

      patch "/api/v1/adjustments/#{pending.id}/reject", params: { review_notes: "Not justified" }, as: :json

      expect_standard_success
      expect(pending.reload).to have_attributes(review_status: "rejected", review_notes: "Not justified")
    end

    it "never lets the creator approve their own adjustment — the owner included" do
      own = adjustment(creator: owner)
      sign_in owner

      patch "/api/v1/adjustments/#{own.id}/approve", as: :json

      expect_standard_error(:forbidden, code: "forbidden")
      expect(own.reload.review_status).to eq("pending_review")
    end

    it "refuses an already decided adjustment" do
      decided = adjustment(status: :approved)
      sign_in approver

      patch "/api/v1/adjustments/#{decided.id}/approve", as: :json
      expect(response).to have_http_status(:forbidden)
    end

    it "refuses review in a locked payroll period" do
      locked = create(:payroll_period, business: business, status: "draft", period_month: 1, period_year: 2026)
      pending = adjustment(on: locked)
      locked.update_column(:status, "paid")
      sign_in approver

      patch "/api/v1/adjustments/#{pending.id}/approve", as: :json
      expect(response).to have_http_status(:forbidden)
      expect(pending.reload.review_status).to eq("pending_review")
    end

    it "answers another business's adjustment with 404" do
      other_business = create(:business)
      foreign = adjustment(biz: other_business, on: create(:payroll_period, business: other_business),
                           user: create(:user, business: other_business),
                           creator: create(:user, business: other_business))
      sign_in approver

      patch "/api/v1/adjustments/#{foreign.id}/approve", as: :json
      expect_standard_error(:not_found, code: "not_found")
    end
  end

  describe "bulk review" do
    it "approves each row independently and reports skipped, failed and out-of-scope ids" do
      ok      = adjustment
      decided = adjustment(status: :approved)
      own     = adjustment(creator: approver)
      other_business = create(:business)
      foreign = adjustment(biz: other_business, on: create(:payroll_period, business: other_business),
                           user: create(:user, business: other_business),
                           creator: create(:user, business: other_business))
      sign_in approver

      post "/api/v1/adjustments/bulk_approve", params: { adjustment_ids: [ ok.id, decided.id, own.id, foreign.id ] }, as: :json

      expect_standard_success
      expect(api_data).to include("succeeded" => 1, "skipped" => 1, "failed" => 1, "not_found" => [ foreign.id ])
      expect(api_data["failures"].map { _1["id"] }).to eq([ own.id ])
      expect(ok.reload.review_status).to eq("approved")
      expect(own.reload.review_status).to eq("pending_review")
    end

    it "is refused without approve_adjustments" do
      sign_in employee
      post "/api/v1/adjustments/bulk_reject", params: { adjustment_ids: [ adjustment.id ] }, as: :json
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "answers an empty selection with 400" do
      sign_in approver
      post "/api/v1/adjustments/bulk_approve", params: { adjustment_ids: [] }, as: :json
      expect_standard_error(:bad_request, code: "bad_request")
    end
  end
end
