require "rails_helper"

# Stock count approval / reopen under real concurrency — TWO database
# connections (a second connection is the only thing a row lock can block).
# The first operation is paused (blocking Queue handshake, no sleeps) inside its
# transaction right after it writes its first movement (AdjustmentPoster#post_item
# for an approval, DocumentVoider#post_reversal! for a reopen) — before commit, while it holds the count and product
# row locks — and the competing operation is started and observed waiting on a
# lock (pg_stat_activity). Each example asserts the SAFE outcome.
#
# Not transactional: refuses to start unless the test database is empty and
# truncates every table afterwards — the harness of
# spec/services/inventory/document_voider_concurrency_spec.rb.
RSpec.describe "Stock count concurrency (two connections)" do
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

  def on_other_connection(&block)
    Thread.new { ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true, &block) }
          .tap { |t| t.report_on_exception = false }
          .tap { |t| (@threads ||= []) << t }
  end

  def wait_for(queue) = Timeout.timeout(10) { queue.pop }
  def result_of(thread) = thread.join(10)&.value || raise("operation did not finish")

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

  # Pauses the first operation right after its first movement is written
  # (inside its transaction, holding its locks) until released.
  def pause_first_recompute
    reached = Queue.new
    release = Queue.new
    calls   = 0
    pause = lambda do |result|
      calls += 1
      if calls == 1
        reached << true
        release.pop
      end
      result
    end
    allow_any_instance_of(Inventory::AdjustmentPoster).to receive(:post_item).and_wrap_original { |original, *args| pause.(original.call(*args)) }
    allow_any_instance_of(Inventory::DocumentVoider).to receive(:post_reversal!).and_wrap_original { |original| pause.(original.call) }
    @releases = (@releases || []) << release
    [ reached, release ]
  end

  let(:business)  { create(:business) }
  let(:counter)   { user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_stock_counts, name: "Counter") }
  let(:approver)  { user_with_stock_permissions(business, *inventory_viewer_permissions, :post_stock_counts, name: "Approver") }
  let(:approver2) do
    user_with_stock_permissions(business, *inventory_viewer_permissions, :post_stock_counts, :view_stock_issues, :confirm_stock_issues,
                                name: "Approver 2")
  end
  let(:main)      { business.warehouses.create!(name: "Main") }
  let(:branch)    { business.branches.create!(name: "Branch", active: true) }
  let(:product)   { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 5, average_cost_price: 5) }

  def receive!(qty)
    r = business.goods_receipts.build(warehouse: main, received_on: Date.current)
    r.items.build(product: product, quantity: qty, unit_cost: 5)
    expect(Inventory::GoodsReceiptPoster.new(r).call.ok?).to be(true)
  end

  def approved_issue(qty)
    issue = business.stock_issues.build(warehouse: main, branch: branch, issued_on: Date.current)
    issue.items.build(product: product, quantity: qty)
    save_stock_issue_in_status!(issue, :approved)
  end

  def completed_count(quantity)
    record_stock_count!(business: business, warehouse: main, counter: counter, lines: [ [ product, quantity ] ], complete: true)
  end

  def approve(count, actor) = Inventory::StockCountApprover.new(stock_count_id: count.id, actor: actor).call
  def reopen(count, actor) = Inventory::StockCountReopener.new(stock_count_id: count.id, actor: actor, reason: "recount").call
  def stock = product.stock_in(main)

  it "two simultaneous approvals post exactly one adjustment", :aggregate_failures do
    receive!(10)
    count = completed_count(7)
    reached, release = pause_first_recompute

    first = on_other_connection { approve(count, approver) }
    wait_for(reached)                                  # adjustment + movement written, not committed
    second = on_other_connection { approve(count, approver2) }
    expect(wait_until_lock_waits("stock_counts")).to be_present
    expect(second.join(0)).to be_nil

    release << true
    results = [ result_of(first), result_of(second) ]
    expect(results.map(&:ok?)).to eq([ true, false ])
    expect(results.last.error).to eq(I18n.t("inventory.stock_counts.errors.not_completed"))
    expect(StockAdjustment.where(stock_count_id: count.id).count).to eq(1)
    expect(InventoryMovement.where(source_type: "StockAdjustment").count).to eq(1)
    expect(stock).to eq(7)
    expect(count.reload.approved_by_id).to eq(approver.id)
  end

  it "two simultaneous reopens reverse the adjustment exactly once", :aggregate_failures do
    receive!(10)
    count = completed_count(7)
    expect(approve(count, approver).ok?).to be(true)
    reached, release = pause_first_recompute

    first = on_other_connection { reopen(count, approver) }
    wait_for(reached)                                  # reversal written, not committed
    second = on_other_connection { reopen(count, approver2) }
    expect(wait_until_lock_waits("stock_counts")).to be_present

    release << true
    results = [ result_of(first), result_of(second) ]
    expect(results.map(&:ok?)).to eq([ true, false ])
    expect(InventoryMovement.where(reason: "reversal").count).to eq(1)
    expect(stock).to eq(10)
    expect(count.reload).to be_in_progress
  end

  # Reservation protection: a count
  # approval may not leave on-hand below what approved issues reserve — it is
  # refused (naming the issue), stock is unchanged, and the issue still posts.
  it "an approval that would leave less than the approved reservations is refused; the issue still posts", :aggregate_failures do
    receive!(10)
    issue = approved_issue(9)                          # reserved 9 of 10
    count = completed_count(8)                         # shortage −2 → 8 < 9

    result = approve(count, approver)
    expect(result.ok?).to be(false)
    expect(result.error).to include(issue.issue_number)
    expect(stock).to eq(10)
    expect(count.reload).to be_completed

    expect(Inventory::StockIssueConfirmationService.new(stock_issue_id: issue.id, actor: approver2).call.ok?).to be(true)
    expect(stock).to eq(1)
  end

  it "an approval racing a receipt keeps the receipt (counted − baseline, not live stock)", :aggregate_failures do
    receive!(10)
    count = completed_count(7)                         # −3
    reached, release = pause_first_recompute

    approval = on_other_connection { approve(count, approver) }
    wait_for(reached)                                  # −3 written, not committed
    receipt = on_other_connection do                   # +10 posted after the count, during approval
      r = business.goods_receipts.build(warehouse: main, received_on: Date.current)
      r.items.build(product: product, quantity: 10, unit_cost: 5)
      Inventory::GoodsReceiptPoster.new(r).call
    end
    # The receipt line's product FK check (FOR KEY SHARE) waits on the approval's product lock.
    expect(wait_until_lock_waits("goods_receipt_items")).to be_present

    release << true
    expect(result_of(approval).ok?).to be(true)
    expect(result_of(receipt).ok?).to be(true)
    expect(stock).to eq(17)                            # 10 − 3 + 10: the receipt is not "counted away"
  end

  it "a reopen whose reversal would leave less than the approved reservations is refused", :aggregate_failures do
    receive!(10)
    count = completed_count(15)                        # overage +5 → 15
    expect(approve(count, approver).ok?).to be(true)
    issue = approved_issue(12)                         # reserved 12 of 15

    result = reopen(count, approver)
    expect(result.ok?).to be(false)                    # reversing −5 would leave 10 < 12
    expect(result.error).to include(issue.issue_number)
    expect(stock).to eq(15)
    expect(count.reload).to be_approved
  end

  # ── Direct quantity entry (2026-11-30): count submissions ────────────────
  describe "count submissions (direct entry, no holds)" do
    let(:colleague) { user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_stock_counts, name: "Colleague") }
    let!(:wax) { business.products.create!(name: "Wax", sku: "WX-1", initial_cost_price: 2, average_cost_price: 2) }
    let(:owner) { create(:user, :owner, business: business) }

    def open_count = record_stock_count!(business: business, warehouse: main, counter: counter, lines: [])

    def submit(count, actor, quantity, product: self.product, **options)
      item = count.items.find_by!(product: product)
      Inventory::StockCountSubmitter.new(stock_count_id: count.id, actor: actor, item_id: item.id,
                                         counted_quantity: quantity.to_s, **options).call
    end

    # Pauses the first submission right after it wrote its count (inside its
    # transaction, holding the count FOR SHARE, the item FOR UPDATE and the
    # product FOR KEY SHARE) until released.
    def pause_first_submission
      reached = Queue.new
      release = Queue.new
      calls   = 0
      allow_any_instance_of(Inventory::StockCountSubmissionWriter).to receive(:write!).and_wrap_original do |original, *args, **kwargs|
        result = original.call(*args, **kwargs)
        calls += 1
        if calls == 1
          reached << true
          release.pop
        end
        result
      end
      @releases = (@releases || []) << release
      [ reached, release ]
    end

    def adjustment_on_other_connection(diff)
      on_other_connection do
        adjustment = business.stock_adjustments.build(warehouse: main, adjusted_on: Date.current, reason: "damaged", created_by: owner)
        adjustment.items.build(product: product, quantity_difference: diff)
        Inventory::AdjustmentPoster.new(adjustment, actor: owner).call
      end
    end

    it "a movement still being written is part of the baseline once it commits — never half-seen", :aggregate_failures do
      receive!(20)
      count = open_count
      reached, release = pause_first_recompute               # the adjustment holds the product FOR UPDATE
      adjustment = adjustment_on_other_connection(-3)
      wait_for(reached)                                      # −3 written, not committed

      submission = on_other_connection { submit(count, counter, 15) }
      expect(wait_until_lock_waits("products")).to be_present   # the baseline read waits for the movement

      release << true
      expect(result_of(adjustment).ok?).to be(true)
      outcome = result_of(submission)
      expect(outcome).to be_ok
      expect(outcome.submission).to have_attributes(system_quantity: 17, difference: -2,
                                                    ledger_position: InventoryMovement.where(product: product).maximum(:id))
      expect(outcome.submission.reconstructed_system_quantity).to eq(17)
    end

    it "a movement started during a submission waits only for that submission, then posts normally", :aggregate_failures do
      receive!(20)
      count = open_count
      reached, release = pause_first_submission
      submission = on_other_connection { submit(count, counter, 18) }
      wait_for(reached)                                      # counted against 20, not committed

      adjustment = adjustment_on_other_connection(-3)
      expect(wait_until_lock_waits("products")).to be_present

      release << true
      expect(result_of(submission).submission).to have_attributes(system_quantity: 20, difference: -2)
      expect(result_of(adjustment).ok?).to be(true)          # never refused by the open count
      expect(stock).to eq(17)
      expect(count.items.find_by!(product: product).reload).to have_attributes(system_quantity: 20, difference: -2)
    end

    it "two employees counting the same product: one count is recorded, the other is told it is already counted", :aggregate_failures do
      receive!(20)
      count = open_count
      submit(count, counter, 0, product: wax)                # counting underway: the count is locked FOR SHARE
      reached, release = pause_first_submission
      first = on_other_connection { submit(count, counter, 18, client_request_id: "a") }
      wait_for(reached)

      second = on_other_connection { submit(count, colleague, 15, client_request_id: "b", expected_revision: 0) }
      expect(wait_until_lock_waits("stock_count_items")).to be_present

      release << true
      expect(result_of(first)).to be_ok
      refused = result_of(second)
      expect(refused).not_to be_ok
      expect(refused.code).to eq(:stale)
      expect(StockCountSubmission.where(stock_count: count, product: product).pluck(:counted_quantity, :submitted_by_id))
        .to eq([ [ 18, counter.id ] ])
    end

    it "the same request sent twice at once is stored once", :aggregate_failures do
      receive!(20)
      count = open_count
      submit(count, counter, 0, product: wax)
      reached, release = pause_first_submission
      first = on_other_connection { submit(count, counter, 18, client_request_id: "same") }
      wait_for(reached)
      duplicate = on_other_connection { submit(count, counter, 18, client_request_id: "same") }
      expect(wait_until_lock_waits("stock_count_items")).to be_present

      release << true
      expect(result_of(first).replayed).to be(false)
      expect(result_of(duplicate)).to have_attributes(ok: true, replayed: true)
      expect(StockCountSubmission.where(stock_count: count, product: product).count).to eq(1)
      expect(AuditLog.where(auditable: count, action: "count_item").count).to eq(2)   # wax + this one
    end

    it "submissions for different products do not wait for each other", :aggregate_failures do
      receive!(20)
      r = business.goods_receipts.build(warehouse: main, received_on: Date.current)
      r.items.build(product: wax, quantity: 5, unit_cost: 2)
      Inventory::GoodsReceiptPoster.new(r).call
      count = open_count
      submit(count, counter, 20)                             # draft → in_progress first

      reached, release = pause_first_submission
      first = on_other_connection { submit(count, counter, 19) }
      wait_for(reached)
      other = on_other_connection { submit(count, colleague, 4, product: wax) }
      expect(result_of(other)).to be_ok                      # finished while the first is still open
      release << true
      expect(result_of(first)).to be_ok
    end

    it "Complete waits for a submission in flight and includes it; a later submission is refused", :aggregate_failures do
      receive!(20)
      r = business.goods_receipts.build(warehouse: main, received_on: Date.current)
      r.items.build(product: wax, quantity: 5, unit_cost: 2)
      Inventory::GoodsReceiptPoster.new(r).call
      count = open_count
      submit(count, counter, 5, product: wax)                 # in_progress

      reached, release = pause_first_submission
      submission = on_other_connection { submit(count, counter, 18) }
      wait_for(reached)
      completion = on_other_connection { Inventory::StockCountCompletion.new(stock_count_id: count.id, actor: counter).call }
      expect(wait_until_lock_waits("stock_counts")).to be_present

      release << true
      expect(result_of(submission)).to be_ok
      expect(result_of(completion)).to be_ok
      expect(count.reload).to be_completed
      expect(count.items.find_by!(product: product)).to have_attributes(counted_quantity: 18, quantity_source: "physical")

      late = submit(count, colleague, 3, product: wax)
      expect(late.code).to eq(:not_editable)
    end
  end
end
