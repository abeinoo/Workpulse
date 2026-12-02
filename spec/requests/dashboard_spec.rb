require "rails_helper"

RSpec.describe "Dashboard", type: :request do
  let(:business) { create(:business, timezone: "Asia/Riyadh") }
  let(:branch)   { create(:branch, business: business) }
  let(:employee) { create(:user, business: business) }
  # "Today" is the business day the dashboard uses (BusinessDay.current: the
  # business timezone and day-start hour), never the UTC calendar day — they
  # differ every evening (21:00–24:00 UTC for Asia/Riyadh).
  let(:business_today) { BusinessDay.current(context: business) }

  # `hour`:00 business-local time on `date`.
  def business_time(date, hour) = date.in_time_zone(business.timezone_object).change(hour: hour)

  before { sign_in employee }

  # ──────────────────────────────────────────────────────────────
  # Payroll is not on Home (2026-12-02) — no payslip, draft or otherwise
  # ──────────────────────────────────────────────────────────────
  describe "GET / (employee dashboard) — payroll visibility" do
    context "when the only payroll entry is in a draft period" do
      let!(:draft_period) { create(:payroll_period, business: business) }
      let!(:draft_entry)  { create(:payroll_entry, payroll_period: draft_period, user: employee) }

      it "does not render the payroll snapshot card" do
        get root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(draft_period.period_label)
      end
    end

    context "when the only payroll entry is in an under_review period" do
      let!(:review_period) { create(:payroll_period, :under_review, business: business) }
      let!(:review_entry)  { create(:payroll_entry, payroll_period: review_period, user: employee) }

      it "does not render the payroll snapshot card" do
        get root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(review_period.period_label)
      end
    end

    context "when there is a finalized payroll period with an entry" do
      let!(:final_period) { create(:payroll_period, :finalized, business: business) }
      let!(:final_entry)  { create(:payroll_entry, payroll_period: final_period, user: employee) }

      it "does not render a payslip on Home" do
        get root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(final_period.period_label)
      end
    end

    context "when there is a paid payroll period with an entry" do
      let!(:paid_period) { create(:payroll_period, :paid, business: business) }
      let!(:paid_entry)  { create(:payroll_entry, payroll_period: paid_period, user: employee) }

      it "does not render a payslip on Home" do
        get root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(paid_period.period_label)
      end
    end

    context "when both draft and finalized entries exist" do
      let!(:draft_period) { create(:payroll_period, :draft,     business: business, period_year: 2026, period_month: 4) }
      let!(:final_period) { create(:payroll_period, :finalized, business: business, period_year: 2026, period_month: 3) }
      let!(:draft_entry)  { create(:payroll_entry, payroll_period: draft_period, user: employee) }
      let!(:final_entry)  { create(:payroll_entry, payroll_period: final_period, user: employee) }

      it "shows neither period on Home" do
        get root_path
        expect(response.body).not_to include(final_period.period_label)
        expect(response.body).not_to include(draft_period.period_label)
      end
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Missing punch-out warning
  # ──────────────────────────────────────────────────────────────
  describe "GET / (employee dashboard) — missing punch-out warning" do
    context "when the employee has an incomplete check-in from yesterday" do
      let!(:yesterday_record) do
        create(:attendance_record, :for_yesterday,
               user: employee, branch: branch,
               date: business_today - 1, work_date: business_today - 1,
               check_in_at: business_time(business_today - 1, 9),
               status: "incomplete")
      end

      it "shows the missing clock-out alert" do
        get root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(I18n.t("dashboard.missing_checkout.title"))
      end
    end

    context "when there is no incomplete record from yesterday" do
      it "does not show the missing clock-out alert" do
        get root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(I18n.t("dashboard.missing_checkout.title"))
      end
    end

    context "when yesterday's record is complete (checked out)" do
      let!(:complete_record) do
        create(:attendance_record, :for_yesterday, :checked_out,
               user: employee, branch: branch,
               date: business_today - 1, work_date: business_today - 1,
               check_in_at: business_time(business_today - 1, 9))
      end

      it "does not show the missing clock-out alert" do
        get root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(I18n.t("dashboard.missing_checkout.title"))
      end
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Upcoming shifts section
  # ──────────────────────────────────────────────────────────────
  describe "GET / (employee dashboard) — upcoming shifts" do
    let(:shift) { create(:shift, :fixed_time, business: business) }

    context "when there are future shift assignments" do
      let!(:future_assignment) do
        create(:shift_assignment,
               user:           employee,
               shift:          shift,
               branch:         branch,
               effective_from: 3.days.from_now.to_date)
      end

      # My Schedule is not on Home; the upcoming shift still shows in the greeting.
      it "shows the upcoming-shift pill but no schedule widget" do
        get root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(I18n.t("dashboard.shift_status.upcoming"))
        expect(response.body).not_to include(I18n.t("dashboard.my_schedule.title"))
      end
    end

    context "when there are no future shift assignments" do
      it "does not show the schedule widget" do
        get root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(I18n.t("dashboard.my_schedule.title"))
      end
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Shift progress bar — must never crash regardless of shift type
  # ──────────────────────────────────────────────────────────────
  describe "GET / (employee dashboard) — shift progress bar" do
    # Helper: create a current shift assignment + an open attendance record for today
    def setup_active_checkin(shift)
      assignment = create(:shift_assignment,
                          user:           employee,
                          shift:          shift,
                          branch:         branch,
                          effective_from: 1.year.ago.to_date)
      create(:attendance_record,
             user:             employee,
             branch:           branch,
             date:             business_today,
             work_date:        business_today,
             check_in_at:      2.hours.ago,
             status:           "incomplete",
             shift_assignment: assignment)
    end

    context "with a fixed-time shift (has start/end times)" do
      let(:fixed_shift) { create(:shift, :fixed_time, business: business) }

      it "renders the progress bar without crashing" do
        setup_active_checkin(fixed_shift)
        expect { get root_path }.not_to raise_error
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("shift-progress")
      end
    end

    context "with an overnight fixed-time shift" do
      let(:overnight_shift) { create(:shift, :overnight, business: business) }

      it "renders the progress bar without crashing" do
        setup_active_checkin(overnight_shift)
        expect { get root_path }.not_to raise_error
        expect(response).to have_http_status(:ok)
      end
    end

    context "with a flexible (hour_based) shift — nil start/end times" do
      let(:flexible_shift) { create(:shift, :hour_based, business: business) }

      it "does not crash and shows the flexible schedule label" do
        setup_active_checkin(flexible_shift)
        expect { get root_path }.not_to raise_error
        expect(response).to have_http_status(:ok)
        expect(response.body).to     include(I18n.t("dashboard.flexible_schedule"))
        expect(response.body).not_to include("shift-progress__bar")
      end
    end

    context "with a legacy shift that has nil times despite fixed_time type" do
      let(:legacy_shift) do
        # Bypass validation to simulate a legacy record with missing times
        shift = build(:shift, shift_type: :fixed_time, start_time: nil, end_time: nil,
                              business: business)
        shift.save!(validate: false)
        shift
      end

      it "does not crash and shows the flexible schedule label" do
        setup_active_checkin(legacy_shift)
        expect { get root_path }.not_to raise_error
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(I18n.t("dashboard.flexible_schedule"))
      end
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Month stats widget — data-gated (hidden when no attendance context)
  # ──────────────────────────────────────────────────────────────
  describe "GET / (employee dashboard) — month stats" do
    context "with no attendance context (no shifts, no records)" do
      it "does not render an empty month stats card" do
        get root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(I18n.t("dashboard.month_stats.title"))
      end
    end

    context "with attendance records this month" do
      let!(:present_record) do
        create(:attendance_record, :checked_out,
               user: employee, branch: branch,
               date: business_today, work_date: business_today)
      end

      it "renders the month stats widget and counts days attended" do
        get root_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(I18n.t("dashboard.month_stats.title"))
        expect(response.body).to include(I18n.t("dashboard.month_stats.present"))
      end
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Composable dashboard — additive permission-based sections
  #
  # The dashboard is composed of independent sections, each gated by
  # permission (visibility) + relationship (scope). A user sees every
  # section they qualify for; personal widgets are universal.
  # ──────────────────────────────────────────────────────────────
  describe "GET / — composable sections" do
    # Block markers (unique, stable hooks rendered only by that block).
    let(:universal_marker) { I18n.t("dashboard.quick_actions.new_request") } # quick bar — always
    let(:month_marker)     { I18n.t("dashboard.month_stats.title") }
    let(:schedule_marker)  { I18n.t("dashboard.my_schedule.title") }
    let(:attendance_marker){ I18n.t("dashboard.not_checked_in") }
    let(:kpis_marker)      { 'data-testid="kpi-checked-in"' }   # today's numbers (team scope)
    let(:pending_marker)   { 'id="home-pending"' }               # needs your action
    # Left Home on 2026-12-02 (their own pages are unchanged) — never rendered.
    let(:branches_marker)  { 'id="home-branches"' }
    let(:payroll_marker)   { 'id="home-payroll"' }
    let(:team_marker)      { I18n.t("dashboard.home.rest_of_team") }
    let(:overview_marker)  { 'id="home-overview"' }               # Business Analytics + Who's here
    # The old per-role section banners — their content now lives in Home's
    # shared sections, so the banners themselves never render again.
    let(:retired_markers) do
      [ I18n.t("dashboard.sections.branch_management"), I18n.t("dashboard.area_manager.section_branch_health") ]
    end

    let(:shift) { create(:shift, :fixed_time, business: business) }

    def future_shift_for(user)
      create(:shift_assignment,
             user:           user,
             shift:          shift,
             branch:         branch,
             effective_from: 3.days.from_now.to_date)
    end

    # A branch with someone assigned today, so branch / team data exists.
    def staff_today(at_branch)
      create(:shift_assignment, user: create(:user, business: business), shift: shift,
                                branch: at_branch, effective_from: business_today - 1)
    end

    def expect_no_retired_sections
      retired_markers.each { |m| expect(response.body).not_to include(m) }
    end

    # 1. Employee only ──────────────────────────────────────────
    context "employee with no permissions and no shifts" do
      it "renders only the universal personal area, no management blocks" do
        sign_in create(:user, business: business)
        get root_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to     include(universal_marker)
        # No empty/irrelevant widgets when there is no data.
        expect(response.body).not_to include(month_marker)
        expect(response.body).not_to include(schedule_marker)
        expect(response.body).not_to include(kpis_marker)
        expect(response.body).not_to include(overview_marker)
        expect(response.body).not_to include(pending_marker)
        expect(response.body).not_to include(branches_marker)
        expect_no_retired_sections
      end
    end

    # 2. Branch Manager with assigned shifts ────────────────────
    context "branch manager who also has an assigned shift" do
      let(:manager) { create(:user, :branch_manager, business: business) }

      it "renders today's numbers and pending actions; no schedule, branch table or payroll" do
        future_shift_for(manager)
        staff_today(Branch.find_by!(branch_manager_id: manager.id))
        sign_in manager
        get root_path

        expect(response).to have_http_status(:ok)
        # Personal schedule survives despite the management role.
        expect(response.body).not_to include(schedule_marker)
        expect(response.body).to include(kpis_marker)
        expect(response.body).to include(pending_marker)
        expect(response.body).not_to include(branches_marker)
        expect(response.body).to include(team_marker)
        expect(response.body).not_to include(payroll_marker) # the trait grants view_payroll
        expect_no_retired_sections
      end
    end

    # 3. Area Manager ───────────────────────────────────────────
    context "area manager (no shifts)" do
      let(:area_mgr) { create(:user, :area_manager, business: business) }

      it "renders the team blocks it oversees, and hides shift widgets" do
        staff_today(Branch.find_by!(area_manager_id: area_mgr.id))
        sign_in area_mgr
        get root_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to     include(universal_marker)
        expect(response.body).to     include(kpis_marker)
        expect(response.body).not_to include(branches_marker)
        expect(response.body).not_to include(schedule_marker)
        expect(response.body).not_to include(month_marker)
        expect_no_retired_sections
      end
    end

    # 4. Accountant ─────────────────────────────────────────────
    context "accountant (no shifts)" do
      let(:accountant) { create(:user, :accountant, business: business) }

      it "renders pending actions but no attendance blocks and no payroll" do
        sign_in accountant
        get root_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to     include(universal_marker)
        expect(response.body).to     include(pending_marker)
        expect(response.body).not_to include(payroll_marker)
        expect(response.body).not_to include(team_marker)
        expect(response.body).not_to include(kpis_marker)
        expect(response.body).not_to include(branches_marker)
        expect(response.body).not_to include(schedule_marker)
        expect_no_retired_sections
      end
    end

    # 5. Owner ──────────────────────────────────────────────────
    context "owner (no shifts)" do
      let(:owner) { create(:user, :owner, business: business) }

      it "renders the business-wide blocks and hides shift widgets" do
        staff_today(branch)
        sign_in owner
        get root_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(universal_marker)
        expect(response.body).to include(kpis_marker)
        expect(response.body).to include(pending_marker)
        expect(response.body).not_to include(branches_marker)
        # Owners must NOT see attendance/schedule/month personal widgets.
        expect(response.body).not_to include(schedule_marker)
        expect(response.body).not_to include(attendance_marker)
        expect(response.body).not_to include(month_marker)
        expect_no_retired_sections
      end
    end

    # 6. User with no shifts ────────────────────────────────────
    context "user with no shift assignments" do
      it "renders the dashboard without the schedule widget and does not crash" do
        sign_in create(:user, business: business)
        expect { get root_path }.not_to raise_error

        expect(response).to have_http_status(:ok)
        expect(response.body).to     include(universal_marker)
        expect(response.body).not_to include(schedule_marker)
      end
    end

    # 7. User with shifts but no management permissions ─────────
    context "plain employee who has shift assignments" do
      it "shows the month widget driven purely by assignment existence" do
        employee_with_shift = create(:user, business: business)
        future_shift_for(employee_with_shift)
        sign_in employee_with_shift
        get root_path

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include(schedule_marker)
        # Upcoming assignment also gives an attendance context → month widget shows.
        expect(response.body).to     include(month_marker)
        # No management blocks without permissions.
        expect(response.body).not_to include(kpis_marker)
        expect(response.body).not_to include(pending_marker)
        expect(response.body).not_to include(branches_marker)
      end
    end

    # 8. Admin — business-wide permission, NO branch/area relationship ──
    context "admin with business-wide permissions but no relationship assignments" do
      let(:admin_role) do
        create(:permission_role, business: business,
               permissions: %w[view_attendance view_payroll view_requests approve_requests view_employees],
               permission_scopes: { "view_attendance" => "business_wide" })
      end
      let(:admin) { create(:user, business: business, permission_role: admin_role) }
      let!(:an_employee) { create(:user, business: business) }

      it "sees every permitted block without any relationship" do
        expect(admin.managed_branch_ids).to be_empty
        expect(admin.area_managed_branch_ids).to be_empty
        expect(admin.owner?).to be(false)
        staff_today(branch)

        sign_in admin
        get root_path

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(kpis_marker)
        expect(response.body).to include(pending_marker)
        expect(response.body).not_to include(branches_marker)
      end
    end
  end

  # ──────────────────────────────────────────────────────────────
  # Quick actions — only what is not already one tap away
  # ──────────────────────────────────────────────────────────────
  describe "GET / — quick actions bar" do
    def quick_bar = Nokogiri::HTML(response.body).at_css(".dashboard-quick-bar")

    it "shows only the new-request shortcut for a plain employee" do
      sign_in create(:user, business: business)
      get root_path

      expect(quick_bar.css("a").map { |a| a["href"] }).to eq([ new_employee_request_path ])
    end

    it "adds each task shortcut with its own permission and never repeats sidebar modules" do
      sign_in create(:user, :owner, business: business)
      get root_path

      expect(quick_bar.css("a").map { |a| a["href"] })
        .to eq([ new_employee_request_path, new_shift_assignment_path, new_shift_assignment_path(temporary: true),
                 new_adjustment_path, new_payroll_period_path, new_admin_attendance_import_path, new_admin_user_path ])
      # No pure navigation (My attendance, Approvals, Employees, Payroll).
      expect(quick_bar.css("a").map { |a| a["href"] })
        .not_to include(attendance_records_path, employee_requests_path, admin_users_path, payroll_periods_path)
    end
  end

  describe "GET / — empty widgets are hidden" do
    # Use widget-unique CSS hooks (the widgets' container classes) rather than
    # labels to avoid false matches against layout chrome.
    it "does not render the latest-payroll or requests widgets with no data" do
      sign_in create(:user, business: business)
      get root_path

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("payroll-summary-card") # latest payroll
      expect(response.body).not_to include("request-row")          # my requests
    end

    context "when the data exists" do
      let!(:paid_period) { create(:payroll_period, :paid, business: business) }
      let!(:paid_entry)  { create(:payroll_entry, payroll_period: paid_period, user: employee) }

      it "does not render a payslip widget on Home" do
        get root_path
        expect(response.body).not_to include("payroll-summary-card")
      end
    end
  end
end
