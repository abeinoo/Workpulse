module Inventory
  # Records ONE product's counted quantity on a draft / in-progress stock count
  # — the counting screen's auto-save (POST …/stock_counts/:id/submissions).
  # There is no "start counting" step and no hold: the submission itself
  # establishes the count time and the ledger baseline
  # (Inventory::StockCountSubmissionWriter), and inventory movements carry on
  # normally before and after it.
  #
  # Rules:
  #   * an uncounted row (or a legacy / system-derived one — never a physical
  #     count) takes the quantity as its count (kind "count");
  #   * a physically counted row given a DIFFERENT quantity — the person edited
  #     the same field — records a new submission (kind "recount", the next
  #     revision) with its own time, employee and baseline; it becomes the
  #     current count. No separate action and no reason. Every earlier
  #     submission is kept (append-only), never shown on the worksheet;
  #   * the same quantity again is acknowledged without a new record;
  #   * a blank quantity is refused (a count is never cleared).
  #
  # Duplicates and ordering:
  #   * client_request_id is the request's idempotency key: a retry, a double
  #     submit or a request whose response was lost returns the stored
  #     submission (replayed) and writes nothing (unique index backstop);
  #   * expected_revision is the revision the screen last saw: an older one is
  #     refused (code :stale) with the current values, so a slow or reordered
  #     request can never overwrite a newer count;
  #   * the item row is locked FOR UPDATE, so two people counting the same
  #     product serialize — the second (sent with the revision it saw) gets
  #     :stale with the stored count instead of overwriting it unseen.
  #
  # Locks: the count row FOR SHARE (FOR UPDATE while still draft, to start the
  # session) — submissions for different products run in parallel, while
  # Complete / Approve / Reopen / Cancel (FOR UPDATE) wait for them and
  # re-check the status; then the item row; then the baseline locks.
  class StockCountSubmitter
    include StockCountService

    Outcome = Struct.new(:ok, :count, :item, :submission, :error, :code, :replayed, keyword_init: true) do
      def ok? = ok
    end

    class Refused < StandardError
      attr_reader :code

      def initialize(code, message)
        @code = code
        super(message)
      end
    end

    def initialize(stock_count_id:, actor:, counted_quantity:, item_id: nil, product_id: nil, client_request_id: nil,
                   expected_revision: nil, source: "screen")
      @stock_count_id    = stock_count_id
      @actor             = actor
      @raw_quantity      = counted_quantity
      @item_id           = item_id.presence
      @product_id        = product_id.presence
      @client_request_id = client_request_id.to_s.strip.first(100).presence
      @expected_revision = expected_revision.presence&.to_i
      @source            = source
    end

    def call
      attempts = 0
      begin
        attempts += 1
        ActiveRecord::Base.transaction { submit! }
      rescue ActiveRecord::RecordNotUnique
        # A concurrent request committed the same idempotency key, or added the
        # same product's row, first: run once more against its committed result.
        retry if attempts < 2
        refused(:conflict, t_error("submission_conflict"))
      end
    rescue Refused => e
      refused(e.code, e.message)
    rescue ActiveRecord::RecordNotFound
      refused(:not_found, t_error("unknown_row"))
    rescue ActiveRecord::RecordInvalid => e
      refused(:invalid, record_error_message(e.record))
    end

    private

    def submit!
      lock_count_for_submission!
      refuse!(:unreachable, WarehouseReach.message) unless count_reachable?
      refuse!(:not_editable, t_error("not_editable")) unless @count.editable_counts?
      quantity = parse_quantity!

      if (replay = replayed_submission)
        return outcome(replay.stock_count_item, replay, replayed: true)
      end

      @item = lock_item!
      # A physically counted row given its own quantity again: already saved —
      # acknowledged, nothing new written (no duplicate history).
      if @item.physical? && @item.counted_quantity.to_d == quantity
        return outcome(@item, latest_submission, replayed: true)
      end

      check_revision!
      started = start_counting
      submission = StockCountSubmissionWriter.new(count: @count, actor: @actor, source: @source)
                                             .write!([ StockCountSubmissionWriter::Row.new(item: @item, quantity: quantity) ],
                                                     client_request_id: @client_request_id).first
      @count.save! if started
      audit!(submission, started)
      outcome(@item, submission, replayed: false)
    end

    # FOR SHARE once counting is underway (a count never returns to draft, so
    # the lock never needs upgrading); FOR UPDATE while draft, because the
    # first submission moves it to in_progress.
    def lock_count_for_submission!
      status = scoped_counts.where(id: @stock_count_id).pick(:status)
      raise ActiveRecord::RecordNotFound if status.nil?

      @count = scoped_counts.lock(status == "draft" ? "FOR UPDATE" : "FOR SHARE").find(@stock_count_id)
    end

    def replayed_submission
      return nil if @client_request_id.nil?

      @count.submissions.includes(:stock_count_item).find_by(client_request_id: @client_request_id)
    end

    def lock_item!
      return @count.items.lock.find(@item_id) if @item_id

      raise ActiveRecord::RecordNotFound if @product_id.nil?

      @count.items.lock.find_by(product_id: @product_id) || add_row!
    end

    # A product scanned that the session did not preload (a new row): an
    # active product of the count's business only.
    def add_row!
      product = Product.where(business_id: @count.business_id).transactable.find(@product_id)
      @count.items.create!(product: product, system_quantity: 0)
    end

    def check_revision!
      return if @expected_revision.nil? || @expected_revision == current_revision

      refuse!(:stale, t_error("stale_count", quantity: quantity_string(@item.counted_quantity)))
    end

    def current_revision
      StockCountSubmission.where(stock_count_item_id: @item.id).maximum(:revision).to_i
    end

    def latest_submission
      StockCountSubmission.where(stock_count_item_id: @item.id).order(:revision).last
    end

    def start_counting
      return false unless @count.draft?

      @count.status     = :in_progress
      @count.started_at = Time.current
      @count.created_by ||= @actor
      true
    end

    def parse_quantity!
      value = @raw_quantity.to_s.strip
      refuse!(:invalid, t_error("quantity_required")) if value.empty?

      BigDecimal(value)
    rescue ArgumentError, TypeError
      refuse!(:invalid, t_error("invalid_quantity", value: value))
    end

    # The submission row is the durable record of the count; the audit entry
    # follows the normal fail-open policy (BUG-003).
    def audit!(submission, started)
      log_audit(actor: @actor, auditable: @count, action: "start_counting",
                changes: { status: %w[draft in_progress] }) if started
      log_audit(actor: @actor, auditable: @count, action: submission.recount? ? "recount_item" : "count_item",
                changes: { counted_quantity: [ quantity_string(submission.previous_quantity), quantity_string(submission.counted_quantity) ] },
                metadata: { count_number: @count.count_number, stock_count_item_id: @item.id,
                            submission_id: submission.id, product_id: submission.product_id,
                            revision: submission.revision, system_quantity: quantity_string(submission.system_quantity),
                            difference: quantity_string(submission.difference), ledger_position: submission.ledger_position,
                            submitted_at: submission.submitted_at.iso8601(6), source: submission.source }.compact)
    end

    def refuse!(code, message) = raise(Refused.new(code, message))

    def outcome(item, submission, replayed:)
      Outcome.new(ok: true, count: @count, item: item, submission: submission, replayed: replayed)
    end

    def refused(code, message)
      item = @item&.persisted? ? @item.reload : nil
      Outcome.new(ok: false, count: @count, item: item, error: message, code: code)
    rescue ActiveRecord::RecordNotFound
      Outcome.new(ok: false, count: @count, error: message, code: code)
    end
  end
end
