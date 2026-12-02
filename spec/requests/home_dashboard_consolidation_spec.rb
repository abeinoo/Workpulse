require "rails_helper"

# Home is the single dashboard (Dashboard + Operations consolidated, 2026-12-02).
# These examples pin the consolidation's guarantees:
# * every pending item appears once, with one set of actions, and only when the
#   viewer may act on it (each workflow's own policy and scope);
# * numbers, alerts and rosters stay inside the viewer's scope (the Operations
#   page's business-wide leaks are not carried over);
# * the Operations page and its sidebar entry are gone;
# * Arabic renders right-to-left with the new headings.
RSpec.describe "Home dashboard consolidation", type: :request do
  let(:business)  { create(:business, timezone: "Asia/Riyadh") }
  let(:today)     { BusinessDay.current(context: business) }
  let(:shift)     { create(:shift, :fixed_time, business: business) }
  let(:manager)   { create(:user, :branch_manager, business: business, preferred_locale: "en") }
  let(:own_branch)   { Branch.find_by!(branch_manager_id: manager.id) }
  let(:other_branch) { create(:branch, business: business, name: "Faraway Branch") }

  def html = Nokogiri::HTML(response.body)

  def staff(branch, first_name)
    create(:user, business: business, first_name: first_name, last_name: "Staff").tap do |u|
      create(:shift_assignment, user: u, shift: shift, branch: branch, effective_from: today - 7)
    end
  end

  def checked_in(user, branch, status: "present")
    create(:attendance_record, user: user, branch: branch, date: today, work_date: today,
                               shift_assignment: user.shift_assignments.first,
                               check_in_at: Time.current - 2.hours, status: status)
  end

  describe "pending employee requests" do
    let(:insider)  { staff(own_branch, "Insider") }
    let(:outsider) { staff(other_branch, "Outsider") }

    it "lists each reviewable request exactly once, with one approve/reject pair" do
      request = create(:employee_request, user: insider, business: business)
      sign_in create(:user, :owner, business: business)
      get root_path

      rows = html.css('[data-testid="pending-request"]')
      expect(rows.size).to eq(1)
      expect(response.body.scan(approve_employee_request_path(request)).size).to eq(1)
      expect(response.body.scan(reject_employee_request_path(request)).size).to eq(1)
    end

    it "hides requests outside the approver's scope, their own, and ones they submitted" do
      create(:employee_request, user: outsider, business: business)
      create(:employee_request, user: manager, business: business)
      create(:employee_request, user: insider, business: business, submitted_by: manager)
      sign_in manager
      get root_path

      expect(html.css('[data-testid="pending-request"]')).to be_empty
      expect(html.at_css('[data-testid="pending-all-clear"]')).to be_present
      expect(response.body).not_to include("Outsider Staff")
    end

    it "shows nothing pending to a user who cannot approve requests" do
      create(:employee_request, user: insider, business: business)
      role = business.permission_roles.create!(name: "Viewer", permissions: %w[view_attendance view_requests])
      viewer = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
      sign_in viewer
      get root_path

      expect(response.body).not_to include('id="home-pending"')
      expect(response.body).not_to include(approve_employee_request_path(EmployeeRequest.last))
    end
  end

  describe "pending payroll adjustments" do
    let(:period) { create(:payroll_period, business: business) }

    it "are never shown to an attendance-only manager (former Home leak)" do
      role = business.permission_roles.create!(name: "Attendance only", permissions: %w[view_attendance])
      attendance_mgr = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
      own_branch.update_column(:branch_manager_id, attendance_mgr.id)
      adj = create(:payroll_adjustment, payroll_period: period, user: staff(own_branch, "Paid"), amount: 777)
      sign_in attendance_mgr
      get root_path

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(adjustment_path(adj))
      expect(html.css('[data-testid="pending-adjustment"]')).to be_empty
    end

    it "lists adjustments an approver may review, but not the ones they created" do
      approver = create(:user, :accountant, business: business)
      reviewable = create(:payroll_adjustment, payroll_period: period)
      own        = create(:payroll_adjustment, payroll_period: period, created_by: approver)
      sign_in approver
      get root_path

      expect(response.body).to include(adjustment_path(reviewable))
      expect(response.body).not_to include(adjustment_path(own))
    end
  end

  describe "pending payroll periods" do
    it "are listed for payroll viewers and hidden from everyone else" do
      period = create(:payroll_period, business: business)
      sign_in create(:user, :accountant, business: business)
      get root_path
      expect(html.css('[data-testid="pending-payroll-period"]').size).to eq(1)
      expect(response.body).to include(payroll_period_path(period))

      sign_in create(:user, business: business)
      get root_path
      expect(response.body).not_to include(payroll_period_path(period))
    end
  end

  describe "today's numbers, alerts and team stay inside the viewer's scope" do
    before do
      checked_in(staff(own_branch, "Punctual"), own_branch)
      checked_in(staff(own_branch, "Tardy"), own_branch, status: "late")
      staff(own_branch, "Missing") # assigned today, no record → absent
      checked_in(staff(other_branch, "Elsewhere"), other_branch, status: "late")
      staff(other_branch, "Gone")
    end

    it "counts and lists only the branch manager's own team" do
      sign_in manager
      get root_path

      kpi = ->(id) { html.at_css(%([data-testid="#{id}"] .stat-card__value)).text.squish }
      expect(kpi.call("kpi-checked-in")).to eq("2 / 3")
      expect(kpi.call("kpi-late")).to eq("1")
      expect(kpi.call("kpi-absent")).to eq("1")

      team = html.css('[data-testid="team-member"]').map(&:text).join(" ")
      expect(team).to include("Punctual Staff", "Tardy Staff", "Missing Staff")
      expect(team).not_to include("Elsewhere Staff", "Gone Staff")
      expect(html.at_css('[data-testid="alert-absences"]').text).to include("Missing Staff")
      expect(html.at_css('[data-testid="alert-absences"]').text).not_to include("Gone Staff")

      branches = html.css('[data-testid="branch-card"]').map(&:text).join(" ")
      expect(branches).to include(own_branch.name)
      expect(branches).not_to include(other_branch.name)
    end

    it "shows the whole business to the owner" do
      sign_in create(:user, :owner, business: business)
      get root_path

      expect(html.at_css('[data-testid="kpi-late"] .stat-card__value').text.squish).to eq("2")
      branches = html.css('[data-testid="branch-card"]').map(&:text).join(" ")
      expect(branches).to include(own_branch.name, other_branch.name)
    end
  end

  describe "the Operations page" do
    it "no longer exists and has no navigation entry" do
      sign_in create(:user, :owner, business: business)
      get "/operations_dashboard"
      expect(response).to have_http_status(:not_found)

      get root_path
      sidebar_text = html.css(".sidebar a").map { |a| a.text.squish }
      expect(sidebar_text).not_to include("Operations", I18n.t("nav.dashboard"))
    end
  end

  describe "Arabic locale" do
    it "renders Home right-to-left with the consolidated headings" do
      arabic = create(:user, :owner, business: business, preferred_locale: "ar")
      checked_in(staff(own_branch, "Punctual"), own_branch)
      sign_in arabic
      get root_path

      expect(response.body).to include('dir="rtl"')
      expect(response.body).to include(I18n.t("dashboard.home.today", locale: :ar),
                                       I18n.t("dashboard.home.needs_action", locale: :ar),
                                       I18n.t("dashboard.home.branches_today", locale: :ar),
                                       I18n.t("dashboard.home.team_today", locale: :ar))
      expect(html.css(".sidebar a").map { |a| a.text.squish }).to include(I18n.t("nav.home", locale: :ar))
    end
  end
end
