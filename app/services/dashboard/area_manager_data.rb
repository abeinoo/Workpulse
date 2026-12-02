module Dashboard
  # Branch-level data for the Home dashboard: the ranked branch performance
  # table (today's status, coverage, month-to-date lateness/absence, health),
  # the branch alerts (coverage shortage, no assignments) and the 7-day
  # attendance trend — for the branches the viewer oversees.
  #
  # Everything is derived from a fixed set of base queries, so the cost does not
  # grow per branch or per employee.
  #
  # "Absent" means: employee had an active ShiftAssignment today for the branch
  # but has no AttendanceRecord for today. It is not the AR status "absent" —
  # that status is rarely written by the system. Assignment-based absence is
  # the operationally meaningful definition.
  #
  # Person-level alerts (absences, missing check-outs) are not built here: Home
  # derives them once from the viewer's employee scope.
  class AreaManagerData
    Result = Struct.new(:managed_branches, :branch_health, :branch_ranking, :branch_alerts,
                        :attendance_trend, keyword_init: true)

    COVERAGE_SHORTAGE_PCT = 60

    def self.call(manager, branch_scope: nil)
      new(manager, branch_scope: branch_scope).call
    end

    # branch_scope: optional array of branch ids to analyse. When omitted, falls
    # back to the branches this user is the area manager of (legacy behaviour).
    # The dashboard passes the user's full accessible-branch scope so that
    # business-wide permission holders see every branch.
    def initialize(manager, branch_scope: nil)
      @manager      = manager
      @branch_scope = branch_scope
      @today        = BusinessDay.current(context: manager.business)
    end

    def call
      Result.new(
        managed_branches: managed_branches,
        branch_health:    branch_health,
        branch_ranking:   branch_ranking,
        branch_alerts:    branch_alerts,
        attendance_trend: attendance_trend
      )
    end

    private

    attr_reader :manager, :today

    # ── Base relations — each executes exactly once ────────────────────────────

    def managed_branches
      @managed_branches ||= begin
        relation = @branch_scope ? Branch.where(id: @branch_scope) : Branch.where(area_manager: manager)
        relation.includes(:branch_manager).active.order(:name).to_a
      end
    end

    def branch_ids
      @branch_ids ||= managed_branches.map(&:id)
    end

    # Hash: branch_id → [user_ids] for branch members. Membership is shift-driven:
    # an employee belongs to a branch while they hold an active ShiftAssignment to
    # it (active today for this current-day dashboard).
    def employees_by_branch
      @employees_by_branch ||= begin
        mapping = Hash.new { |h, k| h[k] = [] }
        ShiftAssignment
          .active_on(today)
          .where(branch_id: branch_ids)
          .joins(:user)
          .where(users: { active: true })
          .distinct
          .pluck(:branch_id, :user_id)
          .each { |bid, uid| mapping[bid] << uid }
        mapping
      end
    end

    def all_employee_ids
      @all_employee_ids ||= employees_by_branch.values.flatten.uniq
    end

    # Array of [user_id, branch_id] for today's shift assignments.
    def today_assignments
      @today_assignments ||= ShiftAssignment
        .active_on(today)
        .where(branch_id: branch_ids)
        .pluck(:user_id, :branch_id)
    end

    def today_records
      @today_records ||= AttendanceRecord
        .active
        .where(user_id: all_employee_ids, date: today)
        .to_a
    end

    # Month-to-date late / absent counts per branch, where the work happened.
    # One GROUP BY for all branches: { [branch_id, status] => count }.
    def month_counts
      @month_counts ||= AttendanceRecord
        .active
        .where(branch_id: branch_ids, work_date: today.beginning_of_month..today)
        .group(:branch_id, :status)
        .count
    end

    # Pending employee requests of each branch's members (one query).
    def pending_by_branch
      @pending_by_branch ||= begin
        user_to_branch = {}
        employees_by_branch.each { |bid, uids| uids.each { |uid| user_to_branch[uid] = bid } }
        counts = Hash.new(0)
        EmployeeRequest.pending.where(user_id: all_employee_ids).pluck(:user_id).each do |uid|
          counts[user_to_branch[uid]] += 1
        end
        counts
      end
    end

    # For trend: user ids per date over the past 7 days (2 queries total).
    def week_checkins
      @week_checkins ||= AttendanceRecord
        .active
        .where(user_id: all_employee_ids, date: (today - 6.days)..today)
        .pluck(:date, :user_id)
        .group_by(&:first)
        .transform_values { |rows| rows.map(&:last).uniq }
    end

    # Shift assignments active at any point in the past 7 days.
    def week_assignments_raw
      @week_assignments_raw ||= ShiftAssignment
        .where(branch_id: branch_ids)
        .where("effective_from <= ?", today)
        .where("effective_to IS NULL OR effective_to >= ?", today - 6.days)
        .pluck(:user_id, :effective_from, :effective_to)
    end

    # ── Branch Health ──────────────────────────────────────────────────────────

    def branch_health
      @branch_health ||= begin
        records_by_branch  = today_records.group_by(&:branch_id)
        assigned_by_branch = Hash.new { |h, k| h[k] = [] }
        today_assignments.each { |uid, bid| assigned_by_branch[bid] << uid }

        managed_branches.map do |branch|
          records       = records_by_branch[branch.id] || []
          assigned_uids = assigned_by_branch[branch.id].uniq
          total_emp     = (employees_by_branch[branch.id] || []).size

          present    = records.count { |r| AttendanceRecord::ATTENDED_STATUSES.include?(r.status) }
          incomplete = records.count { |r| r.status == "incomplete" }
          late       = records.count(&:counts_as_late?)
          checked_in = present + incomplete
          active_now = records.count { |r| r.check_in_at.present? && !r.checked_out? }

          # Absent: had a shift today but no check-in at all.
          absent = (assigned_uids - records.map(&:user_id)).size

          att_pct = assigned_uids.empty? ? 0 : (checked_in * 100.0 / assigned_uids.size).round

          {
            branch:           branch,
            total_employees:  total_emp,
            assigned_today:   assigned_uids.size,
            checked_in:       checked_in,
            active_now:       active_now,
            late:             late,
            absent:           absent,
            # Workforce coverage: shortfall / surplus against today's assignments.
            gap:              [ assigned_uids.size - checked_in, 0 ].max,
            surplus:          [ checked_in - assigned_uids.size, 0 ].max,
            month_late:       AttendanceRecord::LATE_STATUSES.sum { |s| month_counts[[ branch.id, s ]].to_i },
            month_absent:     month_counts[[ branch.id, "absent" ]].to_i,
            pending_requests: pending_by_branch[branch.id],
            att_pct:          att_pct,
            health:           derive_health(att_pct, absent)
          }
        end
      end
    end

    def derive_health(att_pct, absent)
      return :green  if att_pct >= 80 && absent == 0
      return :red    if att_pct < COVERAGE_SHORTAGE_PCT || absent > 2
      :yellow
    end

    # Highest attendance first; ties keep alphabetical order.
    def branch_ranking
      branch_health.sort_by.with_index { |bh, i| [ -bh[:att_pct], i ] }
    end

    # ── Branch alerts ──────────────────────────────────────────────────────────

    def branch_alerts
      @branch_alerts ||= begin
        alerts = []

        # Coverage shortages: branches below the threshold today.
        branch_health.select { |bh| bh[:att_pct] < COVERAGE_SHORTAGE_PCT && bh[:assigned_today] > 0 }.each do |bh|
          alerts << { type: :coverage_shortage, branch: bh[:branch], att_pct: bh[:att_pct], absent: bh[:absent] }
        end

        # Branches with no shift assignments today at all.
        assigned_branch_ids = today_assignments.map(&:last).uniq
        empty_branches = managed_branches.reject { |b| assigned_branch_ids.include?(b.id) }
        alerts << { type: :no_assignments, branches: empty_branches } unless empty_branches.empty?

        alerts
      end
    end

    # ── 7-Day Attendance Trend ─────────────────────────────────────────────────

    def attendance_trend
      7.times.map { |i| today - i.days }.reverse.map do |date|
        assigned = week_assignments_raw
          .count { |_uid, ef, et| ef <= date && (et.nil? || et >= date) }

        # Unique employees who checked in on this date (regardless of status).
        present = (week_checkins[date] || []).size

        pct = assigned.zero? ? 0 : (present * 100.0 / assigned).round

        { date: date, present: present, assigned: assigned, pct: pct }
      end
    end
  end
end
