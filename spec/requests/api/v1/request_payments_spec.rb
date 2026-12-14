require "rails_helper"

# /api/v1 advance payment and the punch-correction prefill
# (Api::V1::RequestPaymentsController).
RSpec.describe "API v1 — request payments and prefill", type: :request do
  around { |example| travel_to(Time.zone.local(2026, 10, 15, 12, 0, 0)) { example.run } }

  let(:business) { create(:business) }
  let(:owner)    { create(:user, :owner, business: business) }
  let(:employee) { create(:user, business: business) }

  def advance_request(*traits, user: employee, **attrs)
    create(:employee_request, :salary_advance, *traits, amount: 2_250.5, user: user, **attrs)
  end

  describe "PATCH /api/v1/employee_requests/:id/pay" do
    it "pays an approved advance, creating the Advance" do
      request_record = advance_request(:approved)
      sign_in owner

      expect { patch "/api/v1/employee_requests/#{request_record.id}/pay", as: :json }.to change(Advance, :count).by(1)

      expect_standard_success
      expect(api_data).to include("id" => request_record.id, "status" => "paid", "amount" => "2250.5")
      expect(request_record.reload.status).to eq("paid")
    end

    it "refuses a request that is not payable (pending) with 422 and pays nothing" do
      request_record = advance_request(:pending)
      sign_in owner

      expect { patch "/api/v1/employee_requests/#{request_record.id}/pay", as: :json }.not_to change(Advance, :count)
      expect_standard_error(:unprocessable_content, code: "business_rule_violation")
    end

    it "is refused without pay_advances" do
      request_record = advance_request(:approved)
      sign_in api_user_with(business, :view_requests, scopes: { "view_requests" => "all_branches" })

      patch "/api/v1/employee_requests/#{request_record.id}/pay", as: :json
      expect_standard_error(:forbidden, code: "forbidden")
      expect(request_record.reload.status).to eq("approved")
    end

    it "never reaches another business's request" do
      foreign = advance_request(:approved, user: create(:user, business: create(:business)))
      sign_in owner

      patch "/api/v1/employee_requests/#{foreign.id}/pay", as: :json
      expect_standard_error(:not_found, code: "not_found")
      expect(foreign.reload.status).to eq("approved")
    end
  end

  describe "POST /api/v1/employee_requests/bulk_pay" do
    it "pays the payable requests, reports skipped and out-of-scope ids" do
      payable  = advance_request(:approved)
      pending  = advance_request(:pending)
      foreign  = advance_request(:approved, user: create(:user, business: create(:business)))
      sign_in owner

      post "/api/v1/employee_requests/bulk_pay", params: { request_ids: [ payable.id, pending.id, foreign.id ] }, as: :json

      expect_standard_success
      expect(api_data["paid"]).to eq([ payable.id ])
      expect(api_data["skipped"].map { _1["id"] }).to eq([ pending.id ])
      expect(api_data["not_found"]).to eq([ foreign.id ])
      expect(api_data["total_amount"]).to eq("2250.5")
      expect(foreign.reload.status).to eq("approved")
    end

    it "answers an empty selection with 400" do
      sign_in owner
      post "/api/v1/employee_requests/bulk_pay", params: { request_ids: [] }, as: :json
      expect_standard_error(:bad_request, code: "bad_request")
    end

    it "is refused without pay_advances" do
      sign_in api_user_with(business, :view_requests, scopes: { "view_requests" => "all_branches" })
      post "/api/v1/employee_requests/bulk_pay", params: { request_ids: [ advance_request(:approved).id ] }, as: :json
      expect_standard_error(:forbidden, code: "forbidden")
    end
  end

  describe "GET /api/v1/employee_requests/attendance_for_date" do
    let(:work_date) { Date.new(2026, 10, 14) }

    it "returns the caller's own punches for the date" do
      create(:attendance_record, user: employee, work_date: work_date, date: work_date,
                                 check_in_at: Time.zone.local(2026, 10, 14, 9, 0), check_out_at: Time.zone.local(2026, 10, 14, 17, 0))
      sign_in employee

      get "/api/v1/employee_requests/attendance_for_date", params: { work_date: work_date.iso8601 }

      expect_standard_success
      expect(api_data).to include("user_id" => employee.id, "work_date" => "2026-10-14", "found" => true)
      expect(api_data["check_in"]).to match(/\A\d{2}:\d{2}\z/)
    end

    it "answers a malformed date with 400" do
      sign_in employee
      get "/api/v1/employee_requests/attendance_for_date", params: { work_date: "yesterday" }
      expect_standard_error(:bad_request, code: "bad_request")
    end

    it "answers an employee the caller may not submit for with 404" do
      sign_in employee
      other = create(:user, business: business)
      get "/api/v1/employee_requests/attendance_for_date", params: { work_date: work_date.iso8601, for_user_id: other.id }
      expect_standard_error(:not_found, code: "not_found")
    end

    it "lets an approver read an employee inside their scope" do
      sign_in owner
      get "/api/v1/employee_requests/attendance_for_date", params: { work_date: work_date.iso8601, for_user_id: employee.id }
      expect_standard_success
      expect(api_data).to include("user_id" => employee.id, "found" => false)
    end
  end
end
