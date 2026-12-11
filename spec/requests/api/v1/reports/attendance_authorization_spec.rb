require "rails_helper"

# F2 (docs/security/permissions_audit_2026-11-28.md): GET /api/v1/reports/attendance
# returns per-employee attendance. It is gated by AttendanceRecordPolicy#summary_report?
# (view_attendance); view_employees / manage_employees alone no longer admit it.
# The report's branch coverage is the caller's own view_attendance branch scope.
RSpec.describe "GET /api/v1/reports/attendance — authorization (F2)", type: :request do
  let(:business)       { create(:business) }
  let(:branch_a)       { create(:branch, business: business) }
  let(:branch_b)       { create(:branch, business: business) }
  let(:employee_a)     { create(:user, business: business) }
  let(:employee_b)     { create(:user, business: business) }
  let(:work_date)      { Date.new(2026, 9, 10) }
  let(:range)          { { start_date: "2026-09-01", end_date: "2026-09-30" } }

  before do
    [ [ employee_a, branch_a ], [ employee_b, branch_b ] ].each do |user, branch|
      create(:attendance_record, :checked_out, business: business, user: user, branch: branch,
             date: work_date, work_date: work_date)
    end
  end

  def report(user, extra = {})
    sign_in user
    get "/api/v1/reports/attendance", params: range.merge(extra), as: :json
  end

  def reported_user_ids = api_data["employees"].map { |row| row["user_id"] }

  describe "without view_attendance → 403, no attendance data" do
    {
      "no permission role"                       => [],
      "view_employees only"                      => %i[view_employees],
      "manage_employees (+ view_employees) only" => %i[view_employees manage_employees]
    }.each do |label, permissions|
      it "refuses #{label}" do
        user = api_user_with(business, *permissions, scopes: permissions.index_with { "all_branches" }.transform_keys(&:to_s))
        report(user)

        expect_legacy_error(:forbidden, message: "Forbidden")
        expect(response.body).not_to include(employee_a.first_name)
      end
    end

    it "refuses before resolving a requested branch (403, not 404)" do
      report(api_user_with(business, :view_employees), branch_id: branch_a.id)
      expect_legacy_error(:forbidden)
    end
  end

  describe "with view_attendance → 200, limited to its own branch scope" do
    it "an All Branches scope sees the whole business" do
      report(api_user_with(business, :view_attendance, scopes: { "view_attendance" => "all_branches" }))
      expect_legacy_success
      expect(reported_user_ids).to contain_exactly(employee_a.id, employee_b.id)
    end

    it "a Selected Branches scope sees only its branches" do
      user = api_user_with(business, :view_attendance)
      manage_branch!(user, branch_a)

      report(user)
      expect_legacy_success
      expect(reported_user_ids).to eq([ employee_a.id ])

      report(user, branch_id: branch_a.id)
      expect(reported_user_ids).to eq([ employee_a.id ])

      report(user, branch_id: branch_b.id)
      expect_legacy_error(:not_found)
    end

    it "never borrows a wider view_employees scope" do
      user = api_user_with(business, :view_employees, :view_attendance, scopes: { "view_employees" => "all_branches" })
      manage_branch!(user, branch_a, permissions: :view_attendance)

      report(user)
      expect(reported_user_ids).to eq([ employee_a.id ])
    end

    it "the owner keeps the business-wide report" do
      report(create(:user, :owner, business: business))
      expect_legacy_success
      expect(reported_user_ids).to contain_exactly(employee_a.id, employee_b.id)
    end
  end

  it "keeps the unrelated report behaviour (invalid date → 422)" do
    report(api_user_with(business, :view_attendance, scopes: { "view_attendance" => "all_branches" }),
           start_date: "bad")
    expect_legacy_error(:unprocessable_content)
    expect(api_json["message"]).to start_with("Invalid date parameter")
  end

  it "still requires a session (Devise 401)" do
    get "/api/v1/reports/attendance", params: range, as: :json
    expect_devise_unauthenticated
  end
end
