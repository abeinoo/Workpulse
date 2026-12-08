require "rails_helper"

# One ACTIVE attendance record per employee and work date under real
# concurrency, with TWO database connections: simultaneous first punches, and a
# fingerprint correction creating the record while Manual Entry creates it. The
# unique index is the guarantee (a validation alone cannot be); whoever loses
# is refused or merged, never duplicated. A pass is not proof that a race is
# impossible.
#
# Harness (empty-database guard, truncation, bounded waits, worker shutdown and
# connection check) as in
# spec/characterization/inventory_purchasing/purchase_request_advance_concurrency_spec.rb.
RSpec.describe "Attendance record creation concurrency (two connections)" do
  self.use_transactional_tests = false

  def self.data_tables(conn) = conn.tables - %w[schema_migrations ar_internal_metadata]

  before do
    @guard_passed = false
    conn  = ActiveRecord::Base.connection
    dirty = self.class.data_tables(conn).select do |table|
      conn.select_value("SELECT EXISTS (SELECT 1 FROM #{conn.quote_table_name(table)})")
    end
    raise "test database not empty (#{dirty.first(5).join(', ')}…): refusing to run a truncating spec" if dirty.any?

    @guard_passed = true
  end

  after do
    survivors, worker_errors = shut_down_workers

    problems = []
    problems << "worker thread(s) still alive after shutdown: #{survivors.map(&:inspect).join(', ')}" if survivors.any?
    connection_check = ConcurrencyConnectionCheck.call if survivors.empty?
    problems.concat(connection_check.blocking) if connection_check

    truncated = @guard_passed && problems.empty?
    if truncated
      conn = ActiveRecord::Base.connection
      conn.truncate_tables(*self.class.data_tables(conn))
    end

    problems.concat(connection_check.leaks) if connection_check
    problems.concat(worker_errors.map { |error| "worker raised #{error.class}: #{error.message}" })
    raise "concurrency cleanup: #{problems.join('; ')}#{' — truncation SKIPPED' unless truncated}" if problems.any?
  end

  def shut_down_workers
    errors  = []
    threads = @threads || []
    join = lambda do |thread, seconds|
      thread.join(seconds)
    rescue StandardError => e
      errors << e
      thread
    end

    completed = false
    begin
      survivors = threads.reject { |thread| join.call(thread, 10) }
      survivors.each(&:kill)
      survivors = survivors.reject { |thread| join.call(thread, 5) }
      completed = true
    ensure
      threads.select(&:alive?).each { |thread| thread.kill && join.call(thread, 5) } unless completed
    end
    [ survivors, errors ]
  end

  # Runs the block on its own thread and database connection, after `start`
  # opens (so both sides begin together).
  def on_other_connection(start, &block)
    Thread.new do
      Timeout.timeout(10) { start.pop }
      ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true, &block)
    end.tap { |t| t.report_on_exception = false }.tap { |t| (@threads ||= []) << t }
  end

  def result_of(thread) = thread.join(15)&.value || raise("operation did not finish")

  def go(start, workers) = workers.times { start << true }

  let(:business)  { create(:business, timezone: "Asia/Riyadh", business_day_start_hour: 0) }
  let(:tz)        { business.timezone_object }
  let(:branch)    { create(:branch, business: business) }
  let(:employee)  { create(:user, business: business) }
  let(:hr)        { create(:user, business: business) }
  let(:work_date) { Date.new(2026, 12, 1) }
  let!(:assignment) do
    shift = Time.use_zone(business.timezone) do
      create(:shift, :fixed_time, business: business, start_time: "09:00", end_time: "18:00")
    end
    create(:shift_assignment, user: employee, branch: branch, shift: shift, effective_from: Date.new(2026, 1, 1))
  end

  def active_count = AttendanceRecord.active.where(user: employee, work_date: work_date).count

  it "two simultaneous first punches of the day leave exactly one active record" do
    start = Queue.new
    first  = on_other_connection(start) { Attendance::PunchService.call(employee: employee, punched_at: tz.local(2026, 12, 1, 9, 0), business: business) }
    second = on_other_connection(start) { Attendance::PunchService.call(employee: employee, punched_at: tz.local(2026, 12, 1, 9, 1), business: business) }
    go(start, 2)

    results = [ result_of(first), result_of(second) ]
    expect(results.count(&:success?)).to be >= 1
    expect(active_count).to eq(1)
  end

  it "a correction creating the record while Manual Entry creates it: one active record, the other side refused" do
    role = create(:permission_role, business: business, permissions: %w[view_requests approve_requests],
                                    permission_scopes: { "approve_requests" => "all_branches" })
    reviewer = create(:user, business: business, permission_role: role)
    request  = create(:employee_request, :punch_edit, user: employee, requested_for_date: work_date,
                                                      requested_check_in_time: "09:00", requested_check_out_time: "17:00")
    expect(request.submitted_record_found).to be(false)

    start = Queue.new
    approval = on_other_connection(start) do
      Requests::Approver.approve(request: EmployeeRequest.find(request.id), reviewed_by: reviewer, confirm_out_of_window: true)
    end
    manual = on_other_connection(start) do
      Attendance::ManualEntryService.call(employee: employee, created_by: hr, work_date: work_date,
                                          check_in: "08:55", check_out: "17:00", notes: "entered by HR")
    end
    go(start, 2)

    outcomes = [ result_of(approval).success?, result_of(manual).success? ]
    expect(outcomes.count(true)).to eq(1)
    expect(active_count).to eq(1)
    expect(request.reload.status).to eq(outcomes.first ? "approved" : "pending")
  end
end
