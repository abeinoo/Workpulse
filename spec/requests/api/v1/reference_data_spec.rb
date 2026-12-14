require "rails_helper"

# Business reference data: /api/v1/departments, /job_titles, /holidays — the
# admin screens' workflows with their own policies; holidays through
# Scheduling::HolidayCalendar (audited).
RSpec.describe "API v1 — reference data", type: :request do
  let(:business) { create(:business) }
  let(:foreign)  { create(:business) }

  describe "departments (manage_settings)" do
    let!(:sales) { business.departments.create!(name: "Sales") }
    let!(:ops)   { business.departments.create!(name: "Operations", active: false) }
    let!(:other) { foreign.departments.create!(name: "Foreign dept") }

    before { sign_in api_user_with(business, :manage_settings) }

    it "lists only the business's departments, filterable by active" do
      get "/api/v1/departments", as: :json
      expect_standard_success
      expect(api_data.map { _1["name"] }).to eq(%w[Operations Sales])

      get "/api/v1/departments", params: { filter: { active: "true" } }
      expect(api_data.map { _1["id"] }).to eq([ sales.id ])
    end

    it "creates, renames, deactivates and deletes" do
      post "/api/v1/departments", params: { department: { name: "Finance" } }, as: :json
      expect_standard_success(:created)
      created = business.departments.find_by!(name: "Finance")

      patch "/api/v1/departments/#{created.id}", params: { department: { name: "Finance & Admin", active: false } }, as: :json
      expect_standard_success
      expect(created.reload).to have_attributes(name: "Finance & Admin", active: false)

      delete "/api/v1/departments/#{created.id}", as: :json
      expect_standard_success
      expect(Department.exists?(created.id)).to be(false)
    end

    it "answers a duplicate name with 422 validation_failed" do
      post "/api/v1/departments", params: { department: { name: "sales" } }, as: :json
      expect_standard_error(:unprocessable_content, code: "validation_failed")
    end

    it "never reaches another business's department" do
      get "/api/v1/departments/#{other.id}", as: :json
      expect_standard_error(:not_found, code: "not_found")

      patch "/api/v1/departments/#{other.id}", params: { department: { name: "Hijack" } }, as: :json
      expect(response).to have_http_status(:not_found)
      expect(other.reload.name).to eq("Foreign dept")
    end
  end

  it "refuses departments without manage_settings / manage_evaluation_templates" do
    sign_in api_user_with(business, :view_attendance)
    get "/api/v1/departments", as: :json
    expect_standard_error(:forbidden, code: "forbidden")
  end

  describe "job titles (manage_employees)" do
    let!(:cashier) { business.job_titles.create!(name: "Cashier") }

    before { sign_in api_user_with(business, :view_employees, :manage_employees) }

    it "lists, creates and deactivates; there is no delete" do
      get "/api/v1/job_titles", as: :json
      expect_standard_success
      expect(api_data.map { _1["name"] }).to eq([ "Cashier" ])

      post "/api/v1/job_titles", params: { job_title: { name: "Stylist" } }, as: :json
      expect_standard_success(:created)

      patch "/api/v1/job_titles/#{cashier.id}", params: { job_title: { active: false } }, as: :json
      expect_standard_success
      expect(cashier.reload.active?).to be(false)

      expect(Rails.application.routes.routes.any? { |r| r.verb == "DELETE" && r.path.spec.to_s.start_with?("/api/v1/job_titles") })
        .to be(false)
    end
  end

  it "refuses job titles without manage_employees / manage_settings" do
    sign_in api_user_with(business, :view_attendance)
    post "/api/v1/job_titles", params: { job_title: { name: "Nope" } }, as: :json
    expect_standard_error(:forbidden, code: "forbidden")
    expect(JobTitle.where(name: "Nope")).not_to exist
  end

  describe "holidays (manage_holidays)" do
    let(:user) { api_user_with(business, :manage_holidays) }
    let!(:eid) do
      Holiday.create!(business: business, date: Date.new(2026, 12, 25), name: "Winter holiday", kind: "public", created_by: user)
    end

    before { sign_in user }

    it "lists a year's holidays" do
      get "/api/v1/holidays", params: { year: 2026 }
      expect_standard_success
      expect(api_data).to contain_exactly(include("id" => eid.id, "date" => "2026-12-25", "kind" => "public"))
      expect(api_json.dig("meta", "year")).to eq(2026)
    end

    it "refuses a malformed year with 400" do
      get "/api/v1/holidays", params: { year: "twenty" }
      expect_standard_error(:bad_request, code: "bad_request")
    end

    it "creates, changes and removes a holiday through the audited calendar" do
      post "/api/v1/holidays", params: { holiday: { date: "2026-01-07", name: "Company day", kind: "company" } }, as: :json
      expect_standard_success(:created)
      created = Holiday.find(api_data["id"])
      expect(AuditLog.where(auditable: created, action: "holiday.created")).to exist

      patch "/api/v1/holidays/#{created.id}", params: { holiday: { name: "Company day off" } }, as: :json
      expect_standard_success
      expect(AuditLog.where(auditable_type: "Holiday", auditable_id: created.id, action: "holiday.updated")).to exist

      delete "/api/v1/holidays/#{created.id}", as: :json
      expect_standard_success
      expect(Holiday.exists?(created.id)).to be(false)
      expect(AuditLog.where(auditable_type: "Holiday", auditable_id: created.id, action: "holiday.deleted")).to exist
    end

    it "answers a duplicate date with 422 validation_failed" do
      post "/api/v1/holidays", params: { holiday: { date: "2026-12-25", name: "Again", kind: "public" } }, as: :json
      expect_standard_error(:unprocessable_content, code: "validation_failed")
    end

    it "never reaches another business's holiday" do
      other = Holiday.create!(business: foreign, date: Date.new(2026, 5, 1), name: "Foreign", kind: "public",
                                       created_by: create(:user, business: foreign))
      patch "/api/v1/holidays/#{other.id}", params: { holiday: { name: "Hijack" } }, as: :json
      expect(response).to have_http_status(:not_found)
      expect(other.reload.name).to eq("Foreign")
    end
  end

  it "refuses holidays without manage_holidays" do
    sign_in api_user_with(business, :view_attendance)
    get "/api/v1/holidays", as: :json
    expect_standard_error(:forbidden, code: "forbidden")
  end

  it "requires a signed-in user" do
    get "/api/v1/departments", as: :json
    expect_standard_error(:unauthorized, code: "unauthenticated")
  end
end
