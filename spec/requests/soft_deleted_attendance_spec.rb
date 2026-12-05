require "rails_helper"

# Soft-deleted attendance records through the HTTP surfaces: the mobile API,
# the API payslip's attendance summary, and the fingerprint correction form /
# review. A deleted record is history — never shown as the day's attendance,
# never counted, never corrected.
RSpec.describe "Soft-deleted attendance records (HTTP)", type: :request do
  let(:business) { create(:business, timezone: "Asia/Riyadh", business_day_start_hour: 0) }
  let(:tz)       { business.timezone_object }
  let(:branch)   { create(:branch, business: business) }
  let(:employee) { create(:user, business: business, preferred_locale: "ar") }
  let!(:assignment) do
    create(:shift_assignment, user: employee, branch: branch, effective_from: Date.new(2026, 1, 1),
                              shift: create(:shift, :fixed_time, business: business))
  end

  def record_on(date, deleted: false, status: "present")
    create(:attendance_record, user: employee, branch: branch, shift_assignment: assignment, date: date, work_date: date,
                               check_in_at: tz.local(date.year, date.month, date.day, 9),
                               check_out_at: tz.local(date.year, date.month, date.day, 17), status: status,
                               worked_minutes: 480, deleted_at: (Time.current if deleted))
  end

  describe "GET /api/v1/attendance/today" do
    it "does not return a deleted record as today's attendance" do
      record_on(BusinessDay.current(context: business), deleted: true)
      sign_in employee
      get "/api/v1/attendance/today", as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]).to be_nil
    end
  end

  describe "GET /api/v1 payroll entry — attendance summary" do
    it "counts only active records" do
      period = create(:payroll_period, :finalized, business: business)
      entry  = create(:payroll_entry, payroll_period: period, user: employee)
      record_on(period.period_start)
      record_on(period.period_start + 1, deleted: true)

      sign_in employee
      get "/api/v1/payroll_periods/#{period.id}/payroll_entries/#{entry.id}", as: :json

      expect(response).to have_http_status(:ok)
      attendance = response.parsed_body.dig("data", "attendance")
      expect(attendance).to include("days_present" => 1, "total_worked_minutes" => 480)
    end
  end

  describe "fingerprint correction with only a deleted record for the date" do
    let(:work_date) { Date.new(2026, 12, 1) }
    let(:manager) do
      role = create(:permission_role, business: business, permissions: %w[view_requests approve_requests])
      create(:user, business: business, permission_role: role, preferred_locale: "ar").tap do |m|
        branch.update_column(:branch_manager_id, m.id)
      end
    end

    before { record_on(work_date, deleted: true) }

    it "the form lookup reads it as no record (flagged deleted), showing none of its times" do
      sign_in employee
      get attendance_for_date_employee_requests_path, params: { work_date: work_date.iso8601 }, as: :json
      expect(response.parsed_body).to include("found" => false, "deleted" => true, "check_in" => nil, "check_out" => nil)
    end

    it "the employee may submit (a new record on approval); the reviewer is told a deleted record exists" do
      sign_in employee
      expect {
        post employee_requests_path, params: { employee_request: {
          request_type: "punch_correction", requested_for_date: work_date.iso8601,
          requested_check_in_time: "09:00", requested_check_out_time: "17:00", reason: "نسيت البصمة",
          acknowledge_out_of_window: "1"
        } }
      }.to change(EmployeeRequest, :count).by(1)
      request = EmployeeRequest.last
      expect(request).to have_attributes(submitted_record_found: false, submitted_attendance_record_id: nil)

      sign_in manager
      get employee_request_path(request)
      page = Nokogiri::HTML(response.body)
      expect(page.at_css("[data-testid='deleted-record-warning']").text.squish)
        .to eq(I18n.t("requests.show.compare.deleted_record_exists", locale: :ar))
      expect(page.at_css("[data-testid='creates-record-warning']")).to be_present
      expect(page.at_css("[data-testid='compare-missing-check-in']")).to be_present
    end
  end
end
