class DashboardController < ApplicationController
  before_action :authenticate_user!

  # Home — the single dashboard (Dashboard + Operations, consolidated
  # 2026-12-02).
  #
  # Sections, in order: header + quick actions → birthdays → personal overview
  # → Business & Workforce Overview → needs your action | alerts & attendance
  # trend → inventory. Payroll, performance insights and branch performance
  # live in their own modules, not on Home.
  #
  # Every section decides for itself whether it renders. Permissions decide
  # visibility; the viewer's configured scope decides which data it shows; an
  # empty data set hides the section. Each fact is shown once: attendance
  # figures come from one employee set (attendance_employee_scope) and one
  # branch set (accessible_branch_ids); every pending item appears in a single
  # list.
  def index
    load_personal_data
    load_birthday_data
    load_team_today     if show_team_today?
    load_branches_today if show_branches_today?
    load_pending_actions
    load_inventory_data if show_inventory_section?
  end

  private

  # ── Visibility gates ──────────────────────────────────────────────────────

  helper_method :show_team_today?,
                :show_branches_today?,
                :show_pending_requests?,
                :show_pending_adjustments?,
                :show_pending_actions?,
                :show_inventory_section?,
                :show_team_birthdays?,
                :business_today,
                :business_wide_attendance?

  # Team today (numbers, attendance alerts, roster): anyone who can view
  # attendance and oversees branches or other employees. Employee-only users
  # (self scope, no management relationship) get neither and see nothing here.
  def show_team_today?
    return @show_team_today if defined?(@show_team_today)

    @show_team_today =
      current_user.can?(:view_attendance) &&
      (accessible_branch_ids.any? || attendance_employee_scope.exists?)
  end

  # Branches today (coverage alerts, 7-day trend, busiest branch): attendance
  # viewers who oversee at least one branch.
  def show_branches_today?
    return @show_branches_today if defined?(@show_branches_today)

    @show_branches_today = current_user.can?(:view_attendance) && accessible_branch_ids.any?
  end

  # Needs your action — employee requests and payroll adjustments. Each keeps
  # its own permission and authorization scope; Home only presents them
  # together. (Payroll periods and line items are handled on the payroll pages.)
  def show_pending_requests?    = current_user.can?(:approve_requests)
  def show_pending_adjustments? = current_user.can?(:approve_adjustments)

  def show_pending_actions?
    show_pending_requests? || show_pending_adjustments?
  end

  # Inventory low-stock alerts: the product stock viewers (view_products /
  # manage_inventory), within each permission's own warehouse scope.
  def show_inventory_section?
    return @show_inventory_section if defined?(@show_inventory_section)

    @show_inventory_section =
      Inventory::WarehousePermissions::PRODUCT_STOCK.any? { current_user.can?(_1) }
  end

  # ── Scope helpers (data scope — never visibility) ─────────────────────────

  # The view_attendance branch grant (OrganizationAccess::BranchAccess) —
  # the single source of the dashboard's attendance reach.
  def attendance_grant
    @attendance_grant ||= current_user.branch_access(:view_attendance)
  end

  # True when the user can see attendance for the whole business: the owner, or
  # a view_attendance scope of All Branches.
  def business_wide_attendance?
    attendance_grant.all?
  end

  # Employees this user may view through view_attendance's branch scope.
  def attendance_employee_scope
    @attendance_employee_scope ||= EmployeeScope.new(current_user).for_grant(attendance_grant)
  end

  # Branches this user oversees on the dashboard: the ACTIVE branches of their
  # view_attendance scope (every active branch for All Branches).
  def accessible_branch_ids
    @accessible_branch_ids ||=
      if business_wide_attendance?
        Branch.for_business(current_user.business).active.pluck(:id)
      else
        Branch.for_business(current_user.business).active.where(id: attendance_grant.branch_ids).pluck(:id)
      end
  end

  def business_today
    @business_today ||= BusinessDay.current(context: current_user.business)
  end

  # ── Personal widgets (universal) ──────────────────────────────────────────
  # Self-owned widgets shown to every user regardless of role: attendance
  # (check-in/out), month stats, personal requests. The current and upcoming
  # shifts drive the greeting's shift pill and whether the month stats show.
  def load_personal_data
    today = business_today

    @today_record    = AttendanceRecord.active.find_by(user: current_user, date: today)
    @current_shift   = ShiftAssignment.current
                                      .includes(:shift, :branch, :source_template)
                                      .find_by(user: current_user)

    # Attendance eligibility is shift-driven. Branch context comes exclusively from
    # active ShiftAssignments — no fallback to permanent user_branches.
    # When mobile attendance is disabled the check-in widget is suppressed entirely;
    # the employee's status card (if already checked in via biometric) still shows.
    @today_branches =
      if current_user.allow_mobile_attendance?
        ShiftAssignment.current
                       .where(user: current_user)
                       .includes(:branch)
                       .filter_map(&:branch)
                       .uniq
      else
        []
      end

    # Warn if the user left an open check-in from yesterday.
    @missing_checkout = AttendanceRecord.active.find_by(
      user: current_user, date: today - 1, status: "incomplete"
    )

    # Next 3 future shift assignments (excludes today/ongoing).
    @upcoming_shifts = ShiftAssignment
      .where(user: current_user)
      .where("effective_from > ?", Date.current)
      .order(:effective_from)
      .includes(:shift, :branch, :source_template)
      .limit(3)

    # Month-to-date attendance counts (anchored on the current business day).
    month_records = AttendanceRecord.active.where(
      user: current_user,
      date: today.beginning_of_month..today
    )
    @month_stats = {
      days_present:  month_records.where(status: AttendanceRecord::ATTENDED_STATUSES).count,
      late_arrivals: month_records.where(status: AttendanceRecord::LATE_STATUSES).count,
      absences:      month_records.where(status: "absent").count,
    }

    # Whether the user participates in attendance at all. Drives the month-stats
    # widget so users with no shifts and no history (e.g. owners) don't see an
    # all-zero card. Cheap: reuses already-loaded values plus one EXISTS.
    @month_attendance_count = @month_stats.values.sum
    @has_attendance_context =
      @today_record.present? || @today_branches.any? ||
      @current_shift.present? || @upcoming_shifts.any? ||
      @month_attendance_count.positive?

    @recent_requests = current_user.employee_requests
                                   .order(created_at: :desc)
                                   .limit(3)

    # Whether any personal widget will render — lets the view skip the personal
    # overview entirely (and its surrounding gap) for users with nothing
    # personal to show, e.g. owners. Derived from already-loaded values.
    # (Home shows no payslip, so it loads none and records no payslip view.)
    @has_personal_widgets =
      @missing_checkout.present? || @has_attendance_context || @recent_requests.any?
  end

  # ── Birthdays ─────────────────────────────────────────────────────────────
  # The viewer's own celebration (once per business day) plus today's team
  # birthdays for anyone who can view employees. The team list is drawn from
  # policy_scope(User), so it never reveals employees the viewer can't access.
  def show_team_birthdays?
    current_user.can?(:view_employees)
  end

  def load_birthday_data
    today = business_today

    @birthday_today = current_user.birthday_on?(today)
    @show_birthday_celebration =
      @birthday_today &&
      !Dashboard::Birthdays::Celebration.shown?(current_user, today)

    @team_birthdays =
      show_team_birthdays? ? Dashboard::Birthdays.team(policy_scope(User), viewer: current_user, date: today) : []
  end

  # ── Team today ────────────────────────────────────────────────────────────
  # Business Analytics (KPIs, trends), Who's here now, the rest of the team and
  # the attendance alerts all come from ONE employee set —
  # attendance_employee_scope — and ONE classification, so every employee
  # appears exactly once and the numbers always match the lists.
  REST_VISIBLE_LIMIT = 10

  def load_team_today
    today     = business_today
    yesterday = today - 1

    members = attendance_employee_scope
                .where(active: true)
                .includes(profile_photo_attachment: :blob)
                .order(:first_name, :last_name)
                .to_a
    member_ids = members.map(&:id)

    # All of today's records per employee. A user has at most one active record
    # per work_date, but two different work_dates can share today's business
    # date, so never assume one record per user.
    records_by_user = AttendanceRecord.active
                                      .where(user_id: member_ids, date: today)
                                      .includes(:branch)
                                      .group_by(&:user_id)

    # Scheduled today = holds a shift assignment active today.
    scheduled_ids = ShiftAssignment.active_on(today)
                                   .where(user_id: member_ids)
                                   .distinct
                                   .pluck(:user_id)
                                   .to_set

    groups = classify_team(members, records_by_user, scheduled_ids)
    @team_here          = groups[:here].sort_by { |_, rec| rec.check_in_at }
    @team_rest          = groups[:absent] + groups[:checked_out] + groups[:off]
    @rest_visible_limit = REST_VISIBLE_LIMIT
    @team_absent        = groups[:absent].map(&:first)

    # Yesterday: one query for the trend deltas, incomplete ones for alerts.
    yesterday_rows = AttendanceRecord.active
                                     .where(user_id: member_ids, date: yesterday)
                                     .pluck(:id, :user_id, :status)
    incomplete_ids = yesterday_rows.select { |_, _, status| status == "incomplete" }.map(&:first)
    @team_missing_checkouts = AttendanceRecord.where(id: incomplete_ids)
                                              .includes(:user)
                                              .order(:check_in_at)
                                              .to_a

    attended_today = (groups[:here] + groups[:checked_out]).map(&:first).map(&:id)
    attended_recs  = attended_today.flat_map { |uid| records_by_user[uid].reject(&:absent?) }
    checked_in     = attended_today.size
    late           = attended_today.count { |uid| records_by_user[uid].any?(&:counts_as_late?) }
    total          = member_ids.size
    worked         = attended_recs.filter_map(&:worked_minutes)

    @team_kpis = {
      checked_in:        checked_in,
      total:             total,
      active_now:        groups[:here].size,
      checked_out:       groups[:checked_out].size,
      late:              late,
      absent:            groups[:absent].size,
      missing_checkouts: @team_missing_checkouts.size,
      attendance_pct:    total.zero? ? 0 : (checked_in * 100.0 / total).round,
      on_time_pct:       total.zero? ? 0 : ([ checked_in - late, 0 ].max * 100.0 / total).round
    }

    # Same per-employee rule for yesterday (an "absent" record is not attendance).
    yesterday_attended = yesterday_rows.reject { |_, _, status| status == "absent" }
    @team_trends = {
      checked_in_delta: checked_in - yesterday_attended.map { _2 }.uniq.size,
      late_delta:       late - yesterday_attended.select { |_, _, status| AttendanceRecord::LATE_STATUSES.include?(status) }
                                                 .map { _2 }.uniq.size,
      avg_work_mins:    worked.empty? ? nil : (worked.sum / worked.size.to_f).round
    }

    # Business Analytics subtitle: the branches a non-business-wide viewer covers.
    @overview_branch_names =
      business_wide_attendance? ? [] : Branch.where(id: accessible_branch_ids).order(:name).pluck(:name)

    # "Request on behalf": EmployeeRequestPolicy#create? for another employee is
    # approve_requests + the employee inside the approver scope — resolved once
    # for the whole team instead of once per row.
    @request_on_behalf_ids =
      if current_user.can?(:approve_requests)
        EmployeeScope.new(current_user)
                     .for_permissions(:approve_requests, :view_requests, :view_employees)
                     .where(id: member_ids)
                     .pluck(:id)
                     .to_set
      else
        Set.new
      end

    # "Edit" (fix a record): AttendanceRecordPolicy#update? — manage_attendance
    # and the employee inside its scope (or the viewer) — resolved once for the
    # whole team instead of once per row.
    @attendance_fix_ids = AttendanceRecordPolicy.writable_employees(current_user, :manage_attendance)
                                                .where(id: member_ids)
                                                .pluck(:id)
                                                .to_set
  end

  # Every member lands in exactly one group, from all of today's records:
  #   here        — an attended record (status ≠ absent) checked in, not out
  #   checked_out — attended record(s) today, all checked out
  #   absent      — scheduled today with no attended record, or an "absent" record
  #   off         — not scheduled, no record
  # Each entry is [user, record] (record = the open one, the latest checked-out
  # one, or nil). Members keep their alphabetical order within a group.
  def classify_team(members, records_by_user, scheduled_ids)
    groups = { here: [], checked_out: [], absent: [], off: [] }
    members.each do |member|
      records  = records_by_user[member.id] || []
      attended = records.reject(&:absent?)
      open     = attended.find { |r| r.check_in_at.present? && r.check_out_at.nil? }

      if open
        groups[:here] << [ member, open ]
      elsif attended.any?
        groups[:checked_out] << [ member, attended.max_by(&:check_out_at) ]
      elsif scheduled_ids.include?(member.id) || records.any?
        groups[:absent] << [ member, nil ]
      else
        groups[:off] << [ member, nil ]
      end
    end
    groups
  end

  # ── Branches today ────────────────────────────────────────────────────────
  def load_branches_today
    data = Dashboard::AreaManagerData.call(current_user, branch_scope: accessible_branch_ids)

    @branch_health    = data.branch_health
    @branch_alerts    = data.branch_alerts
    @attendance_trend = data.attendance_trend
    @busiest_branch   = @branch_health.select { |bh| bh[:active_now].positive? }.max_by { |bh| bh[:active_now] }
  end

  # ── Needs your action (requests + adjustments) ───────────────────────────
  # Each list is the workflow's own authorization scope; Home only presents it.
  PENDING_LIST_LIMIT = 6

  def load_pending_actions
    load_pending_requests    if show_pending_requests?
    load_pending_adjustments if show_pending_adjustments?

    @pending_total = @pending_requests_count.to_i + @pending_adjustments_count.to_i
  end

  # Only requests this user may approve or reject — EmployeeRequestPolicy#approve?
  # expressed as one query: the request is in policy scope and its employee is in
  # the approver scope (approve_requests → view_requests → view_employees), and
  # the viewer neither owns nor submitted it. A request therefore appears once,
  # with one set of actions; the view re-checks approve? per displayed row.
  def load_pending_requests
    me             = current_user.id
    approver_scope = EmployeeScope.new(current_user)
                                  .for_permissions(:approve_requests, :view_requests, :view_employees)
                                  .select(:id)
    base = policy_scope(EmployeeRequest)
             .pending
             .where(user_id: approver_scope)
             .where.not(user_id: me)
             .where("employee_requests.submitted_by_id IS NULL OR employee_requests.submitted_by_id <> ?", me)

    @pending_requests_by_type = base.group(:request_type).count
    @pending_requests_count   = @pending_requests_by_type.values.sum
    @pending_requests         = base.includes(:user).order(created_at: :asc).limit(PENDING_LIST_LIMIT).to_a
  end

  # Pending adjustments within the Adjustments policy scope (view/manage
  # adjustments + its configured scope), excluding the viewer's own creations
  # (creator ≠ approver, Payroll::AdjustmentApproval). Reviewed on its own page;
  # Remove is offered where PayrollAdjustmentPolicy#destroy? allows it.
  def load_pending_adjustments
    base = policy_scope(PayrollAdjustment)
             .pending
             .where("payroll_adjustments.created_by_id IS NULL OR payroll_adjustments.created_by_id <> ?", current_user.id)

    @pending_adjustments_count = base.count
    @pending_adjustments       = base.includes(:user, :payroll_period).order(created_at: :asc).limit(PENDING_LIST_LIMIT).to_a
  end

  # ── Inventory ─────────────────────────────────────────────────────────────
  LOW_STOCK_LIMIT = 8

  def load_inventory_data
    # A notification surface: only notifiable alerts (a pair whose dashboard
    # alerts were turned off stays off; reports still list every detected one).
    alerts = Inventory::LowStockQuery.new(
      current_user.business, warehouse_ids: current_user.inventory_warehouse_ids(*Inventory::WarehousePermissions::PRODUCT_STOCK)
    ).alerts.select(&:notifiable?)
    @inventory_low_stock_count = alerts.size
    @inventory_low_stock       = alerts.first(LOW_STOCK_LIMIT)
    # Product thumbnails read preloaded images only (ProductThumbnailHelper).
    products = @inventory_low_stock.map(&:product).uniq(&:object_id)
    ActiveRecord::Associations::Preloader.new(records: products, associations: Product::IMAGE_PRELOAD).call if products.any?
  end
end
