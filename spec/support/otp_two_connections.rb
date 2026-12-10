# Two-connection harness for the OTP concurrency specs (Verification, D16
# races). Same contract as the inventory concurrency specs: real commits, no
# transactional fixtures, an empty-database guard before, bounded waits, worker
# shutdown + ConcurrencyConnectionCheck + truncation after. Include with
#   include_context "otp two connections"
RSpec.shared_context "otp two connections" do
  self.use_transactional_tests = false

  def self.otp_data_tables(conn) = conn.tables - %w[schema_migrations ar_internal_metadata]

  before do
    @otp_guard_passed = false
    conn  = ActiveRecord::Base.connection
    dirty = self.class.otp_data_tables(conn).select do |table|
      conn.select_value("SELECT EXISTS (SELECT 1 FROM #{conn.quote_table_name(table)})")
    end
    raise "test database not empty (#{dirty.first(5).join(', ')}…): refusing to run a truncating spec" if dirty.any?

    @otp_guard_passed = true
  end

  after do
    errors = []
    survivors = (@otp_threads || []).reject do |thread|
      thread.join(10)
    rescue StandardError => e
      errors << e
      true
    end
    survivors.each { |t| t.kill && t.join(5) }

    problems = []
    problems << "worker thread(s) still alive: #{survivors.size}" if survivors.any?
    check = ConcurrencyConnectionCheck.call if survivors.empty?
    problems.concat(check.blocking) if check

    truncated = @otp_guard_passed && problems.empty?
    if truncated
      conn = ActiveRecord::Base.connection
      conn.truncate_tables(*self.class.otp_data_tables(conn))
    end
    problems.concat(check.leaks) if check
    problems.concat(errors.map { |e| "worker raised #{e.class}: #{e.message}" })
    raise "otp concurrency cleanup: #{problems.join('; ')}#{' — truncation SKIPPED' unless truncated}" if problems.any?
  end

  # Runs the block on its own thread and database connection.
  def on_other_connection(&block)
    Thread.new { ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true, &block) }
          .tap { |t| t.report_on_exception = false }
          .tap { |t| (@otp_threads ||= []) << t }
  end

  # A thread's value, which may legitimately be false or nil.
  def value_of(thread)
    raise "operation did not finish" unless thread.join(10)

    thread.value
  end

  # Starts all blocks together (a shared gate) and returns their values.
  def race(*blocks)
    gate = Queue.new
    threads = blocks.map { |block| on_other_connection { gate.pop && block.call } }
    blocks.size.times { gate << true }
    threads.map { |t| value_of(t) }
  end
end
