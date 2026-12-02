module Dashboard
  # Secondary analytics for Home, loaded lazily (Turbo frame) and cached for
  # CACHE_TTL. Core daily figures (KPIs, attendance status, pending actions,
  # alerts) never go through here — they stay live.
  #
  # Cache isolation: every key carries the business, the viewer, the business
  # day, a fingerprint of the viewer's permissions and scopes, and a digest of
  # the exact data scope (employee / branch ids) the result was computed from.
  # A result is therefore never served to another user, nor to the same user
  # after their access or scope changed.
  #
  # Only plain values (ids, scores, codes) are cached; callers re-load records
  # through the viewer's live scope before rendering.
  class Insights
    CACHE_TTL     = 10.minutes
    TOP_LIMIT     = 5
    ANOMALY_LIMIT = 8
    AT_RISK_SCORE = 55
    MIN_SCORED_DAYS = 3

    PerformanceResult = Struct.new(:anomalies, :top, :at_risk, keyword_init: true)

    def self.cache_key(viewer:, section:, day:, scope_ids:)
      # Access fingerprint through the Organization & Access interfaces: the
      # granted permissions and each one's configured scope.
      granted = OrganizationAccess::Authorization.granted_permissions(viewer).map(&:to_s).sort
      access  = [ viewer.owner?, granted, granted.map { |perm| viewer.scope_for(perm) } ]
      [
        "home-insights/v1", section,
        "b#{viewer.business_id}", "u#{viewer.id}", day.iso8601,
        Digest::SHA256.hexdigest(access.to_json),
        Digest::SHA256.hexdigest(Array(scope_ids).map(&:to_s).sort.join(","))
      ].join("/")
    end

    # Month-to-date attendance anomalies and performance scores for the given
    # employees (already limited to the viewer's attendance scope by the
    # caller). A fixed number of queries — the month's records (with their
    # shifts), the users, and the biometric evidence punches — then detection and
    # scoring run in memory (Attendance::AnomalyDetector, Employee::PerformanceScorer).
    def self.performance(viewer:, employee_ids:, day:)
      key = cache_key(viewer: viewer, section: "performance", day: day, scope_ids: employee_ids)
      Rails.cache.fetch(key, expires_in: CACHE_TTL) do
        new(employee_ids: employee_ids, day: day).performance
      end
    end

    def initialize(employee_ids:, day:)
      @employee_ids = employee_ids
      @from         = day.beginning_of_month
      @to           = day
    end

    def performance
      records_by_user = AttendanceRecord.active
                                        .where(user_id: @employee_ids, work_date: @from..@to)
                                        .includes(shift_assignment: :shift)
                                        .order(:work_date)
                                        .to_a
                                        .group_by(&:user_id)
      users = User.where(id: records_by_user.keys).includes(:business).to_a
      punches = users.any? ? Attendance::AnomalyDetector.bio_punch_times_by_user(
        user_ids: users.map(&:id), business: users.first.business, from: @from, to: @to
      ) : {}

      anomalies = users.filter_map do |user|
        found = Attendance::AnomalyDetector.new(user: user, from: @from, to: @to, records: records_by_user[user.id],
                                                bio_punch_times: punches.fetch(user.id, [])).detect
        next if found.empty?

        { user_id: user.id, count: found.size,
          severity: found.min_by { |a| severity_rank(a.severity) }&.severity&.to_s,
          codes: found.map(&:code).uniq.map(&:to_s) }
      end

      scored = users.filter_map do |user|
        result = Employee::PerformanceScorer.call(user: user, from: @from, to: @to, records: records_by_user[user.id])
        next if result.total_days < MIN_SCORED_DAYS

        { user_id: user.id, score: result.score, grade: result.grade.to_s }
      end

      PerformanceResult.new(
        anomalies: anomalies.sort_by { |a| [ -a[:count], severity_rank(a[:severity]) ] }.first(ANOMALY_LIMIT),
        top:       scored.sort_by { |r| -r[:score] }.first(TOP_LIMIT),
        at_risk:   scored.select { |r| r[:score] < AT_RISK_SCORE }.sort_by { |r| r[:score] }.first(TOP_LIMIT)
      )
    end

    private

    def severity_rank(sev) = { "danger" => 0, "warning" => 1, "info" => 2 }.fetch(sev.to_s, 3)
  end
end
