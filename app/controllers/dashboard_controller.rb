class DashboardController < ApplicationController
  before_action :authenticate_user!

  # Home — the single, comprehensive dashboard (Dashboard + Operations,
  # consolidated 2026-12-02).
  #
  # Sections, in order: header + quick actions → personal widgets → today's
  # KPIs → attendance overview & trends → pending actions → alerts → branch
  # performance → team status → performance insights → payroll overview →
  # inventory → birthdays.
  #
  # Every section decides for itself whether it renders. Permissions decide
  # visibility; the viewer's configured scope decides which data it shows; an
  # empty data set hides the section. Each fact is shown once: attendance
  # figures come from one employee set (attendance_employee_scope) and one
  # branch set (accessible_branch_ids); every pending item appears in a single
  # list. Core daily figures are live; secondary analytics (performance
  # insights, payroll recommendations) load lazily and are cached.
  def index
    load_personal_data
    load_birthday_data
    load_team_today       if show_team_today?
    load_branches_today   if show_branches_today?
    load_pending_actions
    load_payroll_overview if show_payroll_overview?
    load_inventory_data   if show_inventory_section?
  end

  # Secondary analytics, loaded lazily into a Turbo frame and cached
  # (Dashboard::Insights). Each section has its own gate; a request for a
  # section the viewer may not see is refused.
  def insights
    case params[:section]
    when "performance"
      return head(:forbidden) unless show_performance_insights?

      load_performance_insights
    when "recommendations"
      return head(:forbidden) unless show_payroll_recommendations?

      load_payroll_recommendations
    else
      return head(:not_found)
    end

    render partial: "dashboard/insights_#{params[:section]}", layout: false
  end

  private

  # ── Visibility gates ──────────────────────────────────────────────────────

  helper_method :show_team_today?,
                :show_branches_today?,
                :show_pending_requests?,
                :show_pending_adjustments?,
                :show_pending_line_items?,
                :show_pending_payroll?,
                :show_pending_actions?,
                :show_performance_insights?,
                :show_payroll_overview?,
                :show_payroll_section?,
                :show_needs_action?,
                :show_payroll_recommendations?,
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

  # Branches today (per-branch status + coverage alerts): attendance viewers
  # who oversee at least one branch.
  def show_branches_today?
    return @show_branches_today if defined?(@show_branches_today)

    @show_branches_today = current_user.can?(:view_attendance) && accessible_branch_ids.any?
  end

  # Pending actions — each workflow keeps its own permission and its own
  # authorization scope; Home only presents them together.
  def show_pending_requests?    = current_user.can?(:approve_requests)
  def show_pending_adjustments? = current_user.can?(:approve_adjustments)
  # Adjustment-sourced payroll line items are reviewed under the same approval
  # rule (Payroll::AdjustmentApproval); their visibility is the line-item
  # policy scope, which requires view_payroll.
  def show_pending_line_items?  = current_user.can?(:approve_adjustments) && current_user.can?(:view_payroll)
  def show_pending_payroll?     = current_user.can?(:view_payroll)

  def show_pending_actions?
    show_pending_requests? || show_pending_adjustments? || show_pending_payroll?
  end

  # Performance insights (anomalies, top performers, at-risk employees — the
  # former Operations panels): view_reports AND view_attendance, over the
  # viewer's attendance employee scope only.
  def show_performance_insights?
    current_user.can?(:view_reports) && show_team_today?
  end

  def show_payroll_overview? = current_user.can?(:view_payroll)

  # The unified Payroll section: the viewer's own payslip (B) and/or payroll
  # management (A + C). Each part keeps its own gate; the section renders when
  # either applies and is absent when neither does.
  def show_payroll_section? = @latest_payroll.present? || show_payroll_overview?

  # "Needs your action" lists requests and adjustments; payroll items live in
  # the Payroll section and are only linked from here.
  def show_needs_action?
    show_pending_requests? || show_pending_adjustments? || @pending_payroll_actions.to_i.positive?
  end

  # Payroll recommendations: exactly the payroll dashboard's audience
  # (PayrollDashboardPolicy#index? — view_payroll + view_payroll_analytics).
  def show_payroll_recommendations? = policy(:payroll_dashboard).index?

  # Inventory low-stock alerts: the product stock viewers (view_products /
  # manage_inventory), within each permission's own warehouse scope.
  def show_inventory_section?
    return @show_inventory_section if defined?(@show_inventory_section)

    @show_inventory_section =
      Inventory::WarehousePermissions::PRODUCT_STOCK.any? { current_user.can?(_1) }
  end

  # ── Scope helpers (data scope — never visibility) ─────────────────────────

  # True when the user can see attendance for the whole business: the owner, or
  # a permission role whose view_attendance scope is explicitly business_wide.
  def business_wide_attendance?
    return @business_wide_attendance if defined?(@business_wide_attendance)

    @business_wide_attendance =
      current_user.owner? ||
      (current_user.can?(:view_attendance) &&
        current_user.scope_for(:view_attendance) == "business")
  end

  # Employees this user may view — honours an explicit view_attendance scope
  # (business_wide for owners/admins) and otherwise falls back to the
  # relationship hierarchy (managed branches / area branches / direct reports).
  def attendance_employee_scope
    @attendance_employee_scope ||=
      if business_wide_attendance?
        EmployeeScope.new(current_user).for_scope("business")
      else
        EmployeeScope.new(current_user).relation
      end
  end

  # Branches this user oversees: every active branch for business-wide users,
  # otherwise the branches they are assigned as branch_manager_id or area_manager_id.
  # Employee branch membership (ShiftAssignment) is intentionally excluded — being
  # assigned to a branch as an employee does not confer management visibility.
  def accessible_branch_ids
    @accessible_branch_ids ||=
      if business_wide_attendance?
        Branch.for_business(current_user.business).active.pluck(:id)
      else
        (current_user.managed_branch_ids + current_user.area_managed_branch_ids).uniq
      end
  end

  def business_today
    @business_today ||= BusinessDay.current(context: current_user.business)
  end

  # ── Personal widgets (universal) ──────────────────────────────────────────
  # Self-owned widgets shown to every user regardless of role: attendance,
  # schedule (assignment-driven), month stats, personal requests/payroll.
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

    # Only show payroll from finalized/paid periods — never show draft payroll.
    @latest_payroll = current_user.payroll_entries
                                  .employee_visible
                                  .joins(:payroll_period)
                                  .order("payroll_periods.period_year DESC, payroll_periods.period_month DESC")
                                  .first
    Payroll::EntryViewAudit.record(actor: current_user, entries: [ @latest_payroll ], source: "dashboard_latest_payslip")

    # Whether any My day widget will render — lets the view skip the personal
    # grid wrapper entirely (and its surrounding gap) for users with nothing
    # personal to show, e.g. owners. The latest payslip is not a My day widget:
    # it is in the unified Payroll section. Derived from already-loaded values.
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
    @branch_ranking   = data.branch_ranking
    @branch_alerts    = data.branch_alerts
    @attendance_trend = data.attendance_trend
    @busiest_branch   = @branch_health.select { |bh| bh[:active_now].positive? }.max_by { |bh| bh[:active_now] }
  end

  # ── Pending actions (HR + Payroll) ────────────────────────────────────────
  # Each list is the workflow's own authorization scope; Home only presents it.
  PENDING_LIST_LIMIT = 6

  def load_pending_actions
    load_pending_requests    if show_pending_requests?
    load_pending_adjustments if show_pending_adjustments?
    load_pending_line_items  if show_pending_line_items?
    load_pending_payroll     if show_pending_payroll?

    # Payroll items (unpaid periods, line items awaiting review) are listed in
    # the Payroll section; the KPI still counts every pending item.
    @pending_payroll_actions = @pending_line_items_count.to_i + @pending_payroll_count.to_i
    @pending_total = @pending_requests_count.to_i + @pending_adjustments_count.to_i + @pending_payroll_actions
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

  # Payroll line items awaiting review, within the line-item policy scope.
  def load_pending_line_items
    @pending_line_items_count = policy_scope(PayrollLineItem).pending_review.count
  end

  # Payroll periods not yet paid, within the payroll policy scope.
  PENDING_PAYROLL_STATUSES = %w[draft under_review branch_review_completed finalized].freeze

  def load_pending_payroll
    base = policy_scope(PayrollPeriod).where(status: PENDING_PAYROLL_STATUSES)

    @pending_payroll_count = base.count
    @pending_payroll       = base.includes(:branch)
                                 .order(period_year: :asc, period_month: :asc)
                                 .limit(PENDING_LIST_LIMIT)
                                 .to_a
  end

  # ── Payroll overview ──────────────────────────────────────────────────────
  RECENT_PAID_LIMIT = 4

  def load_payroll_overview
    periods = policy_scope(PayrollPeriod)
    @payroll_status_counts = periods.group(:status).count
    # Paid periods only — open ones are already listed under pending actions.
    @recent_paid_periods   = periods.where(status: "paid")
                                    .includes(:branch)
                                    .order(period_year: :desc, period_month: :desc)
                                    .limit(RECENT_PAID_LIMIT)
                                    .to_a
  end

  # ── Lazily loaded insights ────────────────────────────────────────────────
  def load_performance_insights
    member_ids = attendance_employee_scope.where(active: true).pluck(:id)
    result     = Dashboard::Insights.performance(viewer: current_user, employee_ids: member_ids, day: business_today)

    ids = (result.anomalies + result.top + result.at_risk).map { _1[:user_id] }.uniq
    # Re-load through the live scope: a cached id outside it is never rendered.
    users = attendance_employee_scope.where(id: ids).includes(profile_photo_attachment: :blob).index_by(&:id)

    @insight_anomalies = result.anomalies.filter_map { |a| (u = users[a[:user_id]]) && a.merge(user: u) }
    @insight_top       = result.top.filter_map       { |r| (u = users[r[:user_id]]) && r.merge(user: u) }
    @insight_at_risk   = result.at_risk.filter_map   { |r| (u = users[r[:user_id]]) && r.merge(user: u) }
  end

  # The payroll dashboard's recommendations, from the payroll the viewer may see
  # (PayrollEntryPolicy scope + visible branches) — same inputs as
  # PayrollDashboardController. Cached per viewer / access / payroll scope.
  RECOMMENDATIONS_LIMIT = 4

  def load_payroll_recommendations
    branch_ids = PayrollEntryPolicy.visible_branch_ids(current_user)
    key = Dashboard::Insights.cache_key(viewer: current_user, section: "recommendations",
                                        day: business_today, scope_ids: Array(branch_ids))
    @recommendations = Rails.cache.fetch(key, expires_in: Dashboard::Insights::CACHE_TTL) do
      Payroll::RecommendationEngine.new(
        business: current_user.business, payroll_entries: policy_scope(PayrollEntry), payroll_branch_ids: branch_ids
      ).recommendations.first(RECOMMENDATIONS_LIMIT)
    end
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
