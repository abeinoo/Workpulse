require "rails_helper"

# /api/v1/salary_payment_holds (list / place / release) and
# GET /api/v1/payroll_periods/:id/bank_transfer_export.
RSpec.describe "API v1 — salary payment holds and bank-transfer export", type: :request do
  let(:business)    { create(:business, timezone: "UTC") }
  let!(:accountant) { create(:user, :accountant, business: business) }
  let(:hr) do
    role = business.permission_roles.create!(
      name: "HR", permissions: %w[view_employees view_payroll view_salary_payment_holds manage_salary_payment_holds],
      permission_scopes: { "view_employees" => "all_branches", "view_payroll" => "all_branches",
                           "view_salary_payment_holds" => "all_branches", "manage_salary_payment_holds" => "all_branches" }
    )
    create(:user, business: business, permission_role: role)
  end
  let(:viewer) do
    role = business.permission_roles.create!(
      name: "Finance view", permissions: %w[view_employees view_payroll view_salary_payment_holds],
      permission_scopes: { "view_employees" => "all_branches", "view_payroll" => "all_branches",
                           "view_salary_payment_holds" => "all_branches" }
    )
    create(:user, business: business, permission_role: role)
  end
  let(:ahmed) { create(:user, business: business, first_name: "Ahmed", last_name: "Held") }

  def place(as: hr, user: ahmed)
    sign_in as
    post "/api/v1/salary_payment_holds", params: { salary_payment_hold: { user_id: user.id, reason: "missing_documents",
                                                                          effective_from: "2026-10-01", notes: "Contract" } },
                                         as: :json
  end

  describe "holds" do
    it "places an audited hold and lists it" do
      place
      expect_standard_success(:created)
      expect(api_data).to include("active" => true, "effective_from" => "2026-10-01",
                                  "employee" => { "id" => ahmed.id, "full_name" => ahmed.full_name })
      hold = SalaryPaymentHold.find(api_data["id"])
      expect(AuditLog.where(auditable: hold)).to exist

      get "/api/v1/salary_payment_holds", as: :json
      expect(api_data.map { _1["id"] }).to eq([ hold.id ])
    end

    it "refuses a second active hold for the same employee with 422" do
      place
      place
      expect_standard_error(:unprocessable_content, code: "business_rule_violation")
      expect(SalaryPaymentHold.active.where(user: ahmed).count).to eq(1)
    end

    it "releases an active hold" do
      place
      hold_id = api_data["id"]

      patch "/api/v1/salary_payment_holds/#{hold_id}/release", params: { release_reason: "Documents received" }, as: :json
      expect_standard_success
      expect(api_data).to include("active" => false, "release_reason" => "Documents received")

      get "/api/v1/salary_payment_holds", params: { status: "released" }
      expect(api_data.map { _1["id"] }).to eq([ hold_id ])
    end

    it "lets a viewer list but not place or release holds" do
      place
      hold_id = api_data["id"]
      sign_in viewer

      get "/api/v1/salary_payment_holds", as: :json
      expect(api_data.map { _1["id"] }).to eq([ hold_id ])

      post "/api/v1/salary_payment_holds", params: { salary_payment_hold: { user_id: ahmed.id, reason: "x", effective_from: "2026-10-01" } }, as: :json
      expect_standard_error(:forbidden, code: "forbidden")
      patch "/api/v1/salary_payment_holds/#{hold_id}/release", as: :json
      expect(response).to have_http_status(:forbidden)
    end

    it "refuses the list without view_salary_payment_holds" do
      sign_in create(:user, business: business)
      get "/api/v1/salary_payment_holds", as: :json
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "answers another business's employee with 404" do
      sign_in hr
      post "/api/v1/salary_payment_holds", params: { salary_payment_hold: { user_id: create(:user).id, reason: "x", effective_from: "2026-10-01" } }, as: :json
      expect_standard_error(:not_found, code: "not_found")
    end

    it "answers a bad status filter with 400" do
      sign_in hr
      get "/api/v1/salary_payment_holds", params: { status: "maybe" }
      expect_standard_error(:bad_request, code: "bad_request")
    end
  end

  describe "bank-transfer export" do
    let(:period) { create(:payroll_period, :finalized, business: business, period_year: 2026, period_month: 4) }
    let!(:entry) do
      create(:payroll_entry, :approved, payroll_period: period, net_salary: 8_500,
                                        user: create(:user, business: business, employee_code: "1001"))
    end

    it "streams the CSV of a finalized period, uncached, and records the salary view" do
      sign_in accountant

      expect { get "/api/v1/payroll_periods/#{period.id}/bank_transfer_export" }
        .to change { AuditLog.where(action: Payroll::EntryViewAudit::ACTION).count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/csv")
      expect(response.headers["Content-Disposition"]).to include("attachment", "payroll_bank_transfer_2026_04.csv")
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(CSV.parse(response.body).first).to eq([ "Employee Code", "Employee Name", "National ID", "Net Salary", "Issues" ])
    end

    # A draft is refused either way: hidden from the scope (404) or visible but
    # not exportable (403), depending on the caller's draft-view permissions.
    it "is refused for a period that is not finalized or paid" do
      draft = create(:payroll_period, business: business, period_year: 2026, period_month: 5, status: "draft")
      sign_in accountant
      get "/api/v1/payroll_periods/#{draft.id}/bank_transfer_export"
      expect(response.status).to be_in([ 403, 404 ])
    end

    # An employee without view_payroll and without an entry in the period does
    # not see the period at all (PayrollPeriodPolicy::Scope), so it is a 404.
    it "is refused without view_payroll" do
      sign_in create(:user, business: business)
      get "/api/v1/payroll_periods/#{period.id}/bank_transfer_export"
      expect(response).to have_http_status(:not_found)
    end
  end
end
