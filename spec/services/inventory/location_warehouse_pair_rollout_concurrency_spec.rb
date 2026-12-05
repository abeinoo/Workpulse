require "rails_helper"

# P0 explicit-pairs rollout under real concurrency: TWO database connections
# run two rollouts whose pairs conflict. The first is paused (blocking Queue
# handshake, no sleeps) inside its batch transaction, after it linked its
# pair, while it holds the business, Location and warehouse locks. The second
# is started and observed waiting on the business row lock (pg_stat_activity);
# once the first commits, the second re-checks under its own locks, refuses,
# and writes nothing. Exactly one association and one audit entry result.
#
# Not transactional: refuses to start unless the test database is empty and
# truncates every table afterwards (the harness of
# spec/services/organization_access/location_lifecycle_concurrency_spec.rb).
RSpec.describe "Explicit-pairs rollout concurrency (two connections)" do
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
    errors    = []
    survivors = (@threads || []).reject do |thread|
      thread.join(10)
    rescue StandardError => e
      errors << e
      true
    end
    survivors.each(&:kill)
    check    = ConcurrencyConnectionCheck.call if survivors.empty?
    problems = survivors.map { |t| "worker still alive: #{t.inspect}" } + Array(check&.blocking)
    if @guard_passed && problems.empty?
      conn = ActiveRecord::Base.connection
      conn.truncate_tables(*self.class.data_tables(conn))
    end
    problems.concat(Array(check&.leaks))
    raise "concurrency cleanup: #{problems.join('; ')}" if problems.any?
  end

  let!(:business) { create(:business) }
  let!(:owner)    { create(:user, :owner, business: business) }
  let!(:hq)       { create(:branch, business: business, name: "HQ", branch_type: "headquarters") }
  let!(:store)    { create(:branch, business: business, name: "Store", branch_type: "warehouse") }
  let!(:spare)    { business.warehouses.create!(name: "Spare", kind: "central") }
  let!(:extra)    { business.warehouses.create!(name: "Extra", kind: "central") }

  def on_other_connection(&block)
    Thread.new { ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true, &block) }
          .tap { |t| t.report_on_exception = false }
          .tap { |t| (@threads ||= []) << t }
  end

  def wait_for(queue) = Timeout.timeout(10) { queue.pop }
  def result_of(thread) = thread.join(10)&.value || raise("rollout did not finish")

  def wait_until_lock_waits(fragment)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
    loop do
      query = ActiveRecord::Base.connection.select_value(<<~SQL)
        SELECT query FROM pg_stat_activity
        WHERE datname = current_database() AND pid <> pg_backend_pid()
          AND wait_event_type = 'Lock' AND query ILIKE #{ActiveRecord::Base.connection.quote("%#{fragment}%")}
        LIMIT 1
      SQL
      return query if query
      raise "no backend waited on a lock for #{fragment} within 10 s" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      Thread.pass
    end
  end

  # Pauses the first association write inside its batch (all locks held, not committed).
  def pause_first_link
    reached = Queue.new
    release = Queue.new
    @releases = [ release ]
    calls = 0
    allow_any_instance_of(Inventory::LocationWarehouseAssociation).to receive(:call).and_wrap_original do |original, **kwargs|
      result = original.call(**kwargs)
      calls += 1
      if calls == 1
        reached << true
        release.pop
      end
      result
    end
    [ reached, release ]
  end

  def rollout_of(pair)
    Inventory::LocationWarehousePairRollout.new(actor: User.find(owner.id), pairs: pair, manual_pairs: pair,
                                                approved_business_ids: business.id.to_s)
  end

  def run(pair)
    on_other_connection do
      rollout_of(pair).execute!
    rescue Inventory::LocationWarehousePairRollout::BatchFailed => e
      e
    end
  end

  {
    "the same warehouse for two Locations" => ->(t) { [ "#{t.hq.id}:#{t.spare.id}", "#{t.store.id}:#{t.spare.id}" ] },
    "two warehouses for the same Location" => ->(t) { [ "#{t.hq.id}:#{t.spare.id}", "#{t.hq.id}:#{t.extra.id}" ] }
  }.each do |label, pairs|
    it "#{label}: exactly one association and one audit entry; the second rollout refuses and writes nothing", :aggregate_failures do
      first_pair, second_pair = instance_exec(self, &pairs)
      reached, release = pause_first_link

      first = run(first_pair)
      wait_for(reached)                          # first holds business, Location, warehouse locks
      second = run(second_pair)
      expect(wait_until_lock_waits("businesses")).to be_present # second waits on the business row

      release << true
      first_result  = result_of(first)
      second_result = result_of(second)

      expect(first_result.map(&:status)).to eq(%w[ASSOCIATED])
      expect(second_result).to be_a(Inventory::LocationWarehousePairRollout::BatchFailed)
      expect(second_result.lines.sole.status).to eq("REFUSED")
      expect(second_result.lines.sole.reason).to match(/already linked .* never overwritten/)

      expect(Warehouse.where.not(associated_branch_id: nil).pluck(:id, :associated_branch_id))
        .to eq([ first_pair.split(":").map(&:to_i).reverse ])
      expect(AuditLog.where(action: "associate_location").count).to eq(1)
      expect(AuditLog.where(action: "associate_location").sole.metadata["source"]).to eq("rollout_pairs")
    end
  end

  # F2 (final review): the rollback after a partial write, proven on a REAL
  # top-level transaction (not a savepoint inside a test transaction) and
  # observed from another connection after the run.
  it "commits nothing when a later pair fails after an earlier one was linked (real transaction)", :aggregate_failures do
    pairs = "#{hq.id}:#{spare.id},#{store.id}:#{extra.id}"
    calls = 0
    allow_any_instance_of(Inventory::LocationWarehouseAssociation).to receive(:call).and_wrap_original do |original, **kwargs|
      calls += 1
      next original.call(**kwargs) if calls == 1 # the first pair is really linked and audited

      Inventory::LocationWarehouseAssociation::Result.new(ok: false, code: :invalid, error: "boom")
    end

    expect(ActiveRecord::Base.connection.current_transaction).not_to be_joinable # no wrapping test transaction
    outcome = result_of(on_other_connection do
      Inventory::LocationWarehousePairRollout.new(actor: User.find(owner.id), pairs: pairs, manual_pairs: pairs,
                                                  approved_business_ids: business.id.to_s).execute!
    rescue Inventory::LocationWarehousePairRollout::BatchFailed => e
      e
    end)

    expect(calls).to eq(2)
    expect(outcome).to be_a(Inventory::LocationWarehousePairRollout::BatchFailed)
    committed = result_of(on_other_connection do
      [ Warehouse.where.not(associated_branch_id: nil).count, AuditLog.where(action: "associate_location").count ]
    end)
    expect(committed).to eq([ 0, 0 ])
  end
end
