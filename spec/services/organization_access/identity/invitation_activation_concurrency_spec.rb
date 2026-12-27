require "rails_helper"

# Account invitation activation under concurrency, proven with TWO database
# connections (a second connection is the only thing a row lock can block).
# The operation under test is paused (blocking Queue handshake, no sleeps)
# inside its row locks; the competing one is started and observed waiting on
# the users row (pg_stat_activity). The harness is the one of
# spec/services/inventory/document_voider_concurrency_spec.rb: not
# transactional, refuses to start unless the test database is empty, and
# truncates every table afterwards.
RSpec.describe "Account invitation activation concurrency (two connections)" do
  include ActiveJob::TestHelper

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
    (@releases || []).each { |release| 2.times { release << true } }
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

  # Runs the block on its own thread and database connection.
  def on_other_connection(&block)
    Thread.new { ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true, &block) }
          .tap { |t| t.report_on_exception = false }
          .tap { |t| (@threads ||= []) << t }
  end

  def wait_for(queue) = Timeout.timeout(10) { queue.pop }
  def result_of(thread) = thread.join(10)&.value || raise("operation did not finish")

  # Bounded wait until another backend is blocked on a lock while running a
  # statement on `table`. Returns the waiting statement.
  def wait_until_lock_waits(table)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
    loop do
      query = ActiveRecord::Base.connection.select_value(<<~SQL)
        SELECT query FROM pg_stat_activity
        WHERE datname = current_database() AND pid <> pg_backend_pid()
          AND wait_event_type = 'Lock' AND query ILIKE #{ActiveRecord::Base.connection.quote("%#{table}%")}
        LIMIT 1
      SQL
      return query if query
      raise "no backend waited on a lock for #{table} within 10 s" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      Thread.pass
    end
  end

  # Pauses the first call of `method` on `receiver` (inside the caller's row
  # locks) until released.
  def pause_first(receiver, method)
    reached = Queue.new
    release = Queue.new
    calls   = 0
    allow(receiver).to receive(method).and_wrap_original do |original, *args, **kwargs, &blk|
      calls += 1
      if calls == 1
        reached << true
        release.pop
      end
      original.call(*args, **kwargs, &blk)
    end
    @releases = (@releases || []) << release
    [ reached, release ]
  end

  let(:email) { "mona.staff@example.com" }
  let!(:business) { create(:business) }
  let!(:admin) { create(:user, :owner, business: business) }
  let!(:pending) { create(:user, :unregistered, business: business, email: email, phone_number: "01012345678") }
  let!(:token) { OrganizationAccess::Identity::AccountInvitations.new.issue!(actor: admin, user_id: pending.id).record.token }
  let!(:grant) do
    flow = OrganizationAccess::Identity::InvitationActivation.new
    handle = perform_enqueued_jobs { flow.start_email_code(token: token) }.record
    flow.verify_email_code(token: token, public_id: handle.public_id, otp_code: otp_code_sent_to(email)).record.token
  end

  def activate = OrganizationAccess::Identity::InvitationActivation.new.activate(token: token, grant: grant)

  it "lets exactly one of two overlapping activations succeed; the second waits on the row, then is refused" do
    reached, release = pause_first(AuditLog, :create!)

    first = on_other_connection { activate }
    wait_for(reached) # account and invitation locked and written — not committed

    second = on_other_connection { activate }
    expect(wait_until_lock_waits("users")).to match(/FOR UPDATE/i)
    expect(second.join(0)).to be_nil

    release << true
    expect(result_of(first)).to be_ok
    expect(result_of(second).error).to eq(:invalid)

    expect(AuditLog.where(action: "account_activated").count).to eq(1)
    expect(AccountInvitation.where.not(used_at: nil).count).to eq(1)
    expect(User.find(pending.id).activated_at).to be_present
    expect(User.count).to eq(2)
  end

  it "never activates twice when both activations start together" do
    start   = Queue.new
    threads = Array.new(2) do
      on_other_connection do
        start.pop
        activate
      end
    end
    2.times { start << true }

    results = threads.map { |thread| result_of(thread) }
    expect(results.count(&:ok?)).to eq(1)
    expect(AuditLog.where(action: "account_activated").count).to eq(1)
  end

  it "refuses an activation that waited for a deactivation in flight" do
    reached, release = pause_first(AccountInvitation, :revoke_unfinished_for!)

    deactivation = on_other_connection { { active: OrganizationAccess::Accounts.toggle_active!(actor: User.find(admin.id), user: User.find(pending.id)) } }
    wait_for(reached) # users row locked, active = false written — not committed

    activation = on_other_connection { activate }
    expect(wait_until_lock_waits("users")).to match(/FOR UPDATE/i)

    release << true
    expect(result_of(deactivation)).to eq(active: false)
    expect(result_of(activation).error).to eq(:invalid)

    stored = User.find(pending.id)
    expect(stored.active).to be(false)
    expect(stored.activated_at).to be_nil
    expect(AccountInvitation.find_by_token(token).revoke_reason).to eq("deactivated")
  end

  it "makes a deactivation wait for an activation in flight, then applies it" do
    reached, release = pause_first(AuditLog, :create!)

    activation = on_other_connection { activate }
    wait_for(reached)

    deactivation = on_other_connection { { active: OrganizationAccess::Accounts.toggle_active!(actor: User.find(admin.id), user: User.find(pending.id)) } }
    expect(wait_until_lock_waits("users")).to match(/FOR UPDATE/i)

    release << true
    expect(result_of(activation)).to be_ok
    expect(result_of(deactivation)).to eq(active: false)

    stored = User.find(pending.id)
    expect(stored.active).to be(false)
    expect(OrganizationAccess::Identity::SignInEligibility.outcome(stored)).to eq(:account_inactive)
    expect(AccountInvitation.find_by_token(token)).to have_attributes(revoked_at: nil)
  end

  it "refuses a new invitation issued while the activation it races is in flight" do
    reached, release = pause_first(AuditLog, :create!)

    activation = on_other_connection { activate }
    wait_for(reached)

    reissue = on_other_connection do
      OrganizationAccess::Identity::AccountInvitations.new.issue!(actor: User.find(admin.id), user_id: pending.id)
    end
    expect(wait_until_lock_waits("users")).to match(/FOR UPDATE/i)

    release << true
    expect(result_of(activation)).to be_ok
    expect(result_of(reissue).error).to eq(:not_eligible)
    expect(AccountInvitation.count).to eq(1)
  end
end
