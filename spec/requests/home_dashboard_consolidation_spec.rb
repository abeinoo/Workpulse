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

  describe "restored sections" do
    before do
      checked_in(staff(own_branch, "Punctual"), own_branch)
      checked_in(staff(own_branch, "Tardy"), own_branch, status: "late")
    end

    it "shows the full KPI set, trends, the ranked branch table and the team roster" do
      sign_in create(:user, :owner, business: business)
      get root_path

      %w[kpi-checked-in kpi-active-now kpi-late kpi-absent kpi-checked-out kpi-missing-checkouts
         kpi-attendance-pct kpi-on-time-pct kpi-pending].each do |id|
        expect(html.at_css(%([data-testid="#{id}"]))).to be_present, id
      end
      expect(html.at_css('[data-testid="attendance-trends"]')).to be_present
      expect(html.css('[data-testid="attendance-trend-7d"] .am-trend-day').size).to eq(7)
      expect(html.css('[data-testid="branch-row"]').map(&:text).join(" ")).to include(own_branch.name)
      groups = html.css('[data-testid="branch-table"] thead .home-table__group').map { _1.text.squish }
      expect(groups).to eq([ I18n.t("dashboard.home.today"), I18n.t("dashboard.home.month_to_date") ])
      expect(html.at_css('[data-testid="branch-table"] tbody th.home-table__pin').text).to include(own_branch.name)
      expect(html.css('[data-testid="workforce-who-here"] [data-testid="team-member"]').map(&:text).join(" "))
        .to include("Punctual Staff", "Tardy Staff")
    end

    it "keeps every roster member reachable beyond the first rows" do
      12.times { |i| staff(own_branch, "Extra#{i}") }
      sign_in create(:user, :owner, business: business)
      get root_path

      expect(html.css('[data-testid="team-member"]').size).to be >= 14
      expect(html.at_css('[data-testid="workforce-rest-more"]')).to be_present
    end

    it "offers Request-on-behalf only for employees inside the approver scope" do
      insider = User.find_by!(first_name: "Punctual")
      outsider = staff(other_branch, "Outsider")
      sign_in manager
      get root_path
      expect(response.body).to include(new_employee_request_path(for_user_id: insider.id))
      expect(response.body).not_to include(new_employee_request_path(for_user_id: outsider.id))

      role = business.permission_roles.create!(name: "Watcher", permissions: %w[view_attendance])
      watcher = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
      own_branch.update_column(:branch_manager_id, watcher.id)
      sign_in watcher
      get root_path
      expect(response.body).to include("Punctual Staff")
      expect(response.body).not_to include(new_employee_request_path(for_user_id: insider.id))
    end

    it "groups pending requests by type" do
      insider = User.find_by!(first_name: "Punctual")
      create(:employee_request, user: insider, business: business)
      create(:employee_request, user: insider, business: business, request_type: :early_leave,
                                requested_for_date: Date.current + 2)
      sign_in manager
      get root_path

      pills = html.at_css('[data-testid="pending-request-types"]').text
      expect(pills).to include(I18n.t("requests.types.late_permission"), I18n.t("requests.types.early_leave"))
    end
  end

  describe "pending adjustment Remove action" do
    let(:period) { create(:payroll_period, business: business) }

    it "follows PayrollAdjustmentPolicy#destroy? (manage_adjustments, pending, unlocked)" do
      adj = create(:payroll_adjustment, payroll_period: period, user: staff(own_branch, "Adjusted"))
      sign_in manager # branch_manager trait: view/manage/approve_adjustments
      get root_path
      expect(html.css("form[action='#{adjustment_path(adj)}'] input[name='_method'][value='delete']")).to be_present

      role = business.permission_roles.create!(name: "Approver", permissions: %w[view_adjustments approve_adjustments],
                                               permission_scopes: { "view_adjustments" => "business" })
      approver = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
      sign_in approver
      get root_path
      expect(response.body).to include(adjustment_path(adj))
      expect(html.css("form[action='#{adjustment_path(adj)}']")).to be_empty
    end
  end

  describe "payroll overview" do
    it "is shown to payroll viewers with counts, and recommendations only to payroll analytics" do
      create(:payroll_period, business: business)
      sign_in create(:user, :accountant, business: business)
      get root_path
      expect(html.at_css('[data-testid="payroll-status-counts"]')).to be_present
      expect(html.at_css("turbo-frame#home-insights-recommendations")).to be_present

      sign_in manager # view_payroll without view_payroll_analytics
      get root_path
      expect(html.at_css('[data-testid="payroll-status-counts"]')).to be_present
      expect(html.at_css("turbo-frame#home-insights-recommendations")).to be_nil
      get dashboard_insights_path(section: "recommendations")
      expect(response).to have_http_status(:forbidden)

      sign_in create(:user, business: business)
      get root_path
      expect(html.at_css('[data-testid="payroll-status-counts"]')).to be_nil
    end

    it "renders the recommendations frame for payroll analytics users" do
      sign_in create(:user, :accountant, business: business)
      get dashboard_insights_path(section: "recommendations")
      expect(response).to have_http_status(:ok)
      expect(html.at_css("turbo-frame#home-insights-recommendations")).to be_present
    end
  end

  describe "performance insights (view_reports AND view_attendance, scoped)" do
    around { |ex| travel_to(Time.zone.local(2026, 11, 20, 12, 0)) { ex.run } }

    def worked_days(user, branch, days)
      days.each do |d|
        create(:attendance_record, user: user, branch: branch, date: d, work_date: d,
                                   shift_assignment: user.shift_assignments.first,
                                   check_in_at: d.in_time_zone(business.timezone_object).change(hour: 9),
                                   status: "late", late_minutes: 45)
      end
    end

    let(:days) { (1..5).map { |i| today - i } }

    def reporting_manager
      role = business.permission_roles.create!(name: "Reporting BM",
                                               permissions: %w[view_attendance view_reports view_employees])
      create(:user, business: business).tap do |u|
        u.update_column(:permission_role_id, role.id)
        own_branch.update_column(:branch_manager_id, u.id)
      end
    end

    it "is refused without view_reports, and has no section on Home" do
      sign_in manager # no view_reports
      get root_path
      expect(html.at_css("turbo-frame#home-insights-performance")).to be_nil
      get dashboard_insights_path(section: "performance")
      expect(response).to have_http_status(:forbidden)
    end

    it "is refused with view_reports but without view_attendance" do
      role = business.permission_roles.create!(name: "Reports only", permissions: %w[view_reports])
      sign_in create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
      get dashboard_insights_path(section: "performance")
      expect(response).to have_http_status(:forbidden)
    end

    it "only ever names employees inside the viewer's attendance scope" do
      worked_days(staff(own_branch, "Inside"), own_branch, days)
      worked_days(staff(other_branch, "Beyond"), other_branch, days)

      sign_in reporting_manager
      get root_path
      expect(html.at_css("turbo-frame#home-insights-performance[loading='lazy']")).to be_present
      get dashboard_insights_path(section: "performance")
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Inside Staff")
      expect(response.body).not_to include("Beyond Staff")

      sign_in create(:user, :owner, business: business)
      get dashboard_insights_path(section: "performance")
      expect(response.body).to include("Inside Staff", "Beyond Staff")
    end

    it "rejects unknown sections" do
      sign_in create(:user, :owner, business: business)
      expect { Rails.application.routes.recognize_path("/dashboard/insights/salaries") }
        .to raise_error(ActionController::RoutingError)
    end
  end

  describe "Business Analytics, Who's here now and the rest of the team" do
    def here_names  = html.css('[data-testid="workforce-who-here"] .team-member__name').map(&:text).map(&:squish)
    def rest_names  = html.css('[data-testid="workforce-rest"] .team-member__name').map(&:text).map(&:squish)
    def kpi(id)     = html.at_css(%([data-testid="#{id}"] .stat-card__value)).text.squish

    let(:owner) { create(:user, :owner, business: business) }

    def unscheduled(first_name) = create(:user, business: business, first_name: first_name, last_name: "Staff")

    it "puts every employee in exactly one place, by today's attendance state" do
      working   = staff(own_branch, "Working")
      checked_in(working, own_branch)
      done      = staff(own_branch, "Done")
      checked_in(done, own_branch).update!(check_out_at: Time.current - 1.hour, status: "present")
      missing   = staff(own_branch, "Missing")                       # scheduled, no record
      marked    = staff(own_branch, "Marked")
      checked_in(marked, own_branch, status: "absent")                  # an "absent" record
      off       = unscheduled("Off")                                    # not scheduled, no record
      # Two records on today's business date (different work_dates): one closed, one open.
      double    = staff(own_branch, "Double")
      checked_in(double, own_branch).update!(work_date: today - 1, check_out_at: Time.current - 3.hours)
      create(:attendance_record, user: double, branch: own_branch, date: today, work_date: today,
                                 shift_assignment: double.shift_assignments.first, check_in_at: Time.current - 1.hour)

      sign_in owner
      get root_path

      expect(here_names).to contain_exactly("Working Staff", "Double Staff")
      expect(rest_names).to include("Done Staff", "Missing Staff", "Marked Staff", "Off Staff")
      all = here_names + rest_names
      expect(all.tally.values.uniq).to eq([ 1 ])
      expect(all).to include(working.full_name, done.full_name, missing.full_name, marked.full_name, off.full_name, double.full_name)

      # Absent (scheduled) first, then checked out, then not scheduled today.
      expect(rest_names.index("Missing Staff")).to be < rest_names.index("Done Staff")
      expect(rest_names.index("Marked Staff")).to be < rest_names.index("Done Staff")
      expect(rest_names.index("Done Staff")).to be < rest_names.index("Off Staff")

      # The numbers are the lists.
      expect(kpi("kpi-active-now")).to eq(here_names.size.to_s)
      expect(kpi("kpi-checked-out")).to eq("1")
      expect(kpi("kpi-absent")).to eq("2")
      expect(kpi("kpi-checked-in")).to start_with("3 /")
    end

    it "keeps Edit / History / Request on the who's-here rows with their checks" do
      present = staff(own_branch, "Present")
      record  = checked_in(present, own_branch)
      sign_in manager
      get root_path

      card = html.css('[data-testid="workforce-who-here"] [data-testid="team-member"]').find { _1.text.include?("Present Staff") }
      expect(card.css("a").map { _1["href"] })
        .to include(edit_attendance_record_path(record), attendance_records_path(user_id: present.id),
                    new_employee_request_path(for_user_id: present.id))

      role = business.permission_roles.create!(name: "View only", permissions: %w[view_attendance])
      viewer = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
      own_branch.update_column(:branch_manager_id, viewer.id)
      sign_in viewer
      get root_path
      card = html.css('[data-testid="workforce-who-here"] [data-testid="team-member"]').find { _1.text.include?("Present Staff") }
      expect(card.css("a").map { _1["href"] }).to eq([ attendance_records_path(user_id: present.id) ])
    end

    it "is the first section, in the approved order" do
      checked_in(staff(own_branch, "Someone"), own_branch)
      create(:payroll_period, business: business)
      sign_in owner
      get root_path

      ids = html.css(".dashboard-compose [id^='home-']").map { _1["id"] }
      order = %w[home-overview home-branches home-pending home-alerts-trend home-payroll]
      expect(ids & order).to eq(order)
      # Who's here now and the rest of the team live inside the overview.
      expect(html.at_css("#home-overview #home-who-here")).to be_present
      expect(html.at_css("#home-overview #home-rest")).to be_present
    end

    it "titles the section by scope: plain for business-wide, with branch names for scoped viewers" do
      staff(own_branch, "Inside")
      staff(other_branch, "Beyond")
      sign_in owner
      get root_path
      expect(html.at_css("#home-overview-title").text.squish).to eq(I18n.t("dashboard.home.business_workforce"))
      expect(html.at_css('[data-testid="overview-scope"]')).to be_nil

      sign_in manager
      get root_path
      expect(html.at_css('[data-testid="overview-scope"]').text).to include(own_branch.name)
      expect(html.at_css('[data-testid="overview-scope"]').text).not_to include(other_branch.name)
    end
  end

  describe "top of Home: birthdays, then the personal widgets, then Business Analytics" do
    around { |ex| travel_to(Time.zone.local(2026, 11, 20, 9, 0)) { ex.run } }

    def top_blocks = html.css(".dashboard-compose .birthday-strip, .dashboard-compose .dashboard-personal, #home-overview")
                         .map { _1["id"] || _1["class"].split.first }

    it "orders birthdays, my day (attendance, schedule), then Business Analytics; the payslip is in Payroll" do
      staff(own_branch, "Cake").update!(date_of_birth: today.change(year: 1990)) # a colleague's birthday
      me = staff(own_branch, "Me")
      me.update_column(:permission_role_id, manager.permission_role_id) # view_employees + view_attendance
      own_branch.update_column(:branch_manager_id, me.id)
      create(:payroll_entry, payroll_period: create(:payroll_period, :paid, business: business), user: me,
                             total_deductions: 350)
      sign_in me
      get root_path

      expect(top_blocks).to eq(%w[birthday-strip dashboard-personal home-overview])
      personal = html.at_css(".dashboard-personal").text
      titles = [ I18n.t("dashboard.today"), I18n.t("dashboard.my_schedule.title") ]
      expect(titles.map { personal.index(_1) }).to eq(titles.map { personal.index(_1) }.sort)
      expect(html.css(".dashboard-personal")).to be_one
      expect(html.at_css(".dashboard-personal .payroll-summary-card")).to be_nil
      expect(html.at_css("#home-payroll [data-testid='my-payslip'] .payroll-summary-card")).to be_present
    end

    it "keeps the whole latest payslip — deductions included — once, from finalized/paid payroll only" do
      me = staff(own_branch, "Me")
      create(:payroll_entry, payroll_period: create(:payroll_period, :paid, business: business), user: me,
                             total_deductions: 350)
      sign_in me
      get root_path

      card = html.css(".payroll-summary-card")
      expect(card.size).to eq(1)
      expect(card.text).to include(I18n.t("payroll.base_salary"), I18n.t("payroll.deductions"), "350", I18n.t("payroll.net_salary"))

      PayrollPeriod.update_all(status: "draft")
      get root_path
      expect(html.css(".payroll-summary-card")).to be_empty
    end

    it "offers check-in at the top to a scheduled employee, and explains when mobile check-in is off" do
      me = staff(own_branch, "Me")
      sign_in me
      get root_path
      expect(html.at_css("#my-attendance form[action='#{attendance_check_in_path}']")).to be_present

      me.update!(allow_mobile_attendance: false)
      get root_path
      expect(html.at_css("#my-attendance")).to be_present
      expect(html.at_css("#my-attendance").text).to include(I18n.t("dashboard.mobile_attendance_disabled"))
      expect(html.at_css("#my-attendance form[action='#{attendance_check_in_path}']")).to be_nil
    end

    it "shows the missing check-out alert once, inside the personal widgets" do
      me = staff(own_branch, "Me")
      create(:attendance_record, user: me, branch: own_branch, date: today - 1, work_date: today - 1,
                                 shift_assignment: me.shift_assignments.first, check_in_at: Time.current - 26.hours)
      sign_in me
      get root_path
      expect(html.css(".missing-punch-alert").size).to eq(1)
      expect(html.at_css(".dashboard-personal .missing-punch-alert")).to be_present
    end

    it "renders no personal block (and no gap) for a user with nothing personal" do
      sign_in create(:user, :owner, business: business)
      get root_path
      expect(html.at_css(".dashboard-personal")).to be_nil
    end
  end

  describe "unified Payroll section: four-role visibility" do
    around { |ex| travel_to(Time.zone.local(2026, 11, 20, 9, 0)) { ex.run } }

    def payroll   = html.at_css("#home-payroll")
    def mine      = html.at_css("#home-payroll [data-testid='my-payslip']")
    def manage    = html.at_css("#home-payroll [data-testid='payroll-management']")
    def summary   = html.at_css("#home-payroll [data-testid='payroll-status-counts']")
    def paid_period(month) = create(:payroll_period, :paid, business: business, period_month: month)
    def payslip_for(user, net:, month: 9) = create(:payroll_entry, payroll_period: paid_period(month), user: user, net_salary: net)

    it "an employee with a payslip sees only their own payslip" do
      me = staff(own_branch, "Me")
      payslip_for(me, net: 4_321)
      colleague = staff(own_branch, "Colleague")
      payslip_for(colleague, net: 9_876, month: 8)
      sign_in me
      get root_path

      expect(html.css("#home-payroll")).to be_one
      expect(mine.text).to include("4,321")
      expect(payroll.text).not_to include("9,876")
      expect(manage).to be_nil
      expect(summary).to be_nil
      expect(html.at_css(".home-payroll--personal-only")).to be_present
    end

    it "a payroll manager without a payslip sees only management" do
      period = create(:payroll_period, business: business) # draft → needs action
      sign_in create(:user, :accountant, business: business)
      get root_path

      expect(mine).to be_nil
      expect(summary).to be_present
      expect(manage.at_css("[data-testid='pending-payroll-period']")).to be_present
      expect(manage.text).to include(period.period_label)
    end

    it "a user with both sees both parts in the one section — and only their own salary" do
      accountant = create(:user, :accountant, business: business)
      payslip_for(accountant, net: 5_555)
      payslip_for(staff(own_branch, "Other"), net: 7_777, month: 8)
      sign_in accountant
      get root_path

      expect(html.css("#home-payroll")).to be_one
      expect(mine.text).to include("5,555")
      expect(mine.text).not_to include("7,777")
      expect(manage).to be_present
      expect(html.at_css(".home-payroll--both")).to be_present
    end

    it "a user with neither sees no Payroll section, and draft payroll is never a personal payslip" do
      me = staff(own_branch, "Me")
      create(:payroll_entry, payroll_period: create(:payroll_period, business: business), user: me) # draft
      sign_in me
      get root_path
      expect(payroll).to be_nil
      expect(html.css(".payroll-summary-card")).to be_empty
    end

    it "lists payroll items in Payroll, links them from Needs your action, and keeps them in the KPI" do
      create(:payroll_period, business: business) # draft
      checked_in(staff(own_branch, "Here"), own_branch)
      sign_in create(:user, :owner, business: business)
      get root_path

      expect(html.at_css("#home-pending [data-testid='pending-payroll-period']")).to be_nil
      expect(html.at_css("#home-payroll [data-testid='pending-payroll-period']")).to be_present
      link = html.at_css("#home-pending [data-testid='pending-payroll-link']")
      expect(link.text).to include("1")
      expect(link.at_css("a")["href"]).to eq("#home-payroll-actions")
      expect(html.at_css('[data-testid="kpi-pending"] .stat-card__value').text.squish).to eq("1")
    end
  end

  describe "adaptive layout" do
    it "sizes My day to the widgets rendered" do
      sign_in staff(own_branch, "Me") # scheduled: attendance, schedule, this month
      get root_path
      expect(html.at_css(".home-myday")["class"]).to include("home-myday--3")
    end

    it "puts Who's here and the rest of the team side by side, or gives one the width when the other is empty" do
      staff(own_branch, "Absent") # scheduled, no record → rest of the team
      sign_in create(:user, :owner, business: business)
      get root_path
      expect(html.at_css(".home-workforce")["class"]).to include("home-workforce--single")
      expect(html.at_css("#home-who-here .home-empty").text).to include(I18n.t("dashboard.owner.no_one_here"))

      checked_in(staff(own_branch, "Here"), own_branch)
      get root_path
      expect(html.at_css(".home-workforce")["class"]).to include("home-workforce--two")
    end

    it "shows the first 8 of a list and keeps the rest one click away" do
      10.times { |i| checked_in(staff(own_branch, "Here#{i}"), own_branch) }
      sign_in create(:user, :owner, business: business)
      get root_path
      here = html.at_css('[data-testid="workforce-who-here"]')
      hidden = here.css('[data-testid="workforce-who-here-more"] [data-testid="team-member"]').size
      expect(hidden).to eq(2)
      expect(here.css('[data-testid="team-member"]').size - hidden).to eq(8)
    end

    it "gives every major section its own container" do
      checked_in(staff(own_branch, "Here"), own_branch)
      create(:payroll_period, business: business)
      sign_in create(:user, :owner, business: business)
      get root_path
      %w[home-overview home-branches home-pending home-alerts-trend home-payroll].each do |id|
        expect(html.at_css("##{id}")["class"]).to include("home-card"), id
      end
      expect(html.at_css("#home-overview")["class"]).to include("home-card--primary")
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
                                       I18n.t("dashboard.home.branch_performance", locale: :ar),
                                       I18n.t("dashboard.home.rest_of_team", locale: :ar),
                                       I18n.t("dashboard.home.business_workforce", locale: :ar),
                                       I18n.t("dashboard.owner.section_who_here", locale: :ar))
      expect(html.css(".sidebar a").map { |a| a.text.squish }).to include(I18n.t("nav.home", locale: :ar))
    end
  end
end
