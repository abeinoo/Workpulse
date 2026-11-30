module Inventory
  # Records counted quantities on a draft / in-progress stock count from the
  # whole count sheet: the counting screen's form submit (the fallback that
  # "Submit for approval" sends, catching anything auto-save did not) and the
  # CSV import. The counting screen saves each product on its own through
  # Inventory::StockCountSubmitter; both write through
  # Inventory::StockCountSubmissionWriter — one submission per counted product,
  # with its own server-side count time and the ledger baseline at that point,
  # so the approval posts counted − on-hand at count time and movements
  # committed afterwards are preserved.
  #
  # Per row:
  #   * blank                  → nothing (a count is never cleared; a legacy or
  #                              system-derived quantity simply stays as it is);
  #   * uncounted row          → its first physical count;
  #   * legacy row             → a physical count (the unverified quantity is
  #                              kept in legacy_counted_quantity);
  #   * system-derived row     → a physical count when the quantity differs from
  #                              its adopted one, or when the person typed in
  #                              the row (entered: true — "Confirm count");
  #   * physically counted row → the same quantity is nothing; a different one
  #                              is a new submission (kind "recount") that
  #                              becomes the current count — unless the sheet
  #                              displayed a value that is no longer the stored
  #                              one (someone else changed it meanwhile): then
  #                              the whole save is refused, never overwriting a
  #                              count the person did not see.
  #
  # entries: [{ id:, product_id:, counted_quantity:, original_counted_quantity:, entered: }]
  # — id names an existing row of this count; product_id alone adds a row
  # (barcode scanner / import). A client-supplied system quantity is never
  # accepted. A row whose submitted quantity equals the displayed
  # original_counted_quantity (and was not typed in) is unchanged and skipped.
  #
  # The count row is locked FOR UPDATE, so a save racing with Complete either
  # lands before the cutoff or is refused, and no auto-save of the same count
  # interleaves with it.
  class StockCountRecorder
    include StockCountService

    NO_NOTES = Object.new.freeze

    # A row or quantity the request can't name (reported, nothing written).
    class InvalidEntry < StandardError; end

    def initialize(stock_count_id:, actor:, entries:, notes: NO_NOTES, source: "sheet")
      @stock_count_id = stock_count_id
      @actor          = actor
      @entries        = Array(entries)
      @notes          = notes
      @source         = source
    end

    def call
      ActiveRecord::Base.transaction do
        lock_count!
        return failure(WarehouseReach.message) unless count_reachable?
        return failure(t_error("not_editable")) unless @count.editable_counts?

        started = start_counting
        changes = record_entries!
        @count.notes = @notes unless @notes.equal?(NO_NOTES)
        @count.save!

        log_audit(actor: @actor, auditable: @count, action: "start_counting",
                  changes: { status: %w[draft in_progress] }) if started
        if changes.any?
          log_audit(actor: @actor, auditable: @count, action: "record_counts",
                    metadata: { count_number: @count.count_number, source: @source, items: changes })
        end
      end
      success
    rescue ActiveRecord::RecordInvalid => e
      failure(record_error_message(e.record))
    rescue InvalidEntry => e
      failure(e.message)
    end

    # The rows touched by the last #call (for callers that report counts).
    def applied_count = @applied_count.to_i

    private

    def record_entries!
      # Every row's product in one query (resolve / validation / submission).
      ActiveRecord::Associations::Preloader.new(records: @count.items.to_a, associations: :product).call
      by_id      = @count.items.index_by(&:id)
      by_product = @count.items.index_by(&:product_id)
      rows = @entries.reject { |entry| unchanged_on_screen?(entry) }.filter_map do |entry|
        item     = resolve_item(entry, by_id, by_product)
        quantity = parse(entry[:counted_quantity])
        next unless counts?(item, quantity, entered: entered?(entry), shown: shown_quantity(entry))

        StockCountSubmissionWriter::Row.new(item: item, quantity: quantity)
      end
      rows = rows.uniq { |row| row.item.product_id }

      changes = rows.map { |row| audit_change(row.item, row.quantity) }
      submissions = StockCountSubmissionWriter.new(count: @count, actor: @actor, source: @source).write!(rows)
      changes.each_with_index { |change, i| change[:system_quantity] = quantity_string(submissions[i].system_quantity) }
      @applied_count = changes.size
      changes
    end

    # Whether the row's quantity is a new physical count (see the class notes).
    def counts?(item, quantity, entered:, shown:)
      return false if quantity.nil?

      if item.physical?
        return false if item.counted_quantity.to_d == quantity
        if shown != :none && shown != item.counted_quantity.to_d
          raise InvalidEntry, t_error("changed_meanwhile", product: item.product&.sku.to_s,
                                                           quantity: quantity_string(item.counted_quantity))
        end

        return true
      end
      # A system-derived row given its own (adopted) quantity back, untyped, is
      # kept as it is; any other quantity on a non-physical row is a count.
      return true if entered || !item.system_derived?

      item.counted_quantity.to_d != quantity
    end

    # The quantity the sheet displayed for the row (:none when not sent — CSV).
    def shown_quantity(entry)
      return :none unless entry.key?(:original_counted_quantity)

      parse(entry[:original_counted_quantity])&.to_d
    end

    def entered?(entry) = ActiveModel::Type::Boolean.new.cast(entry[:entered]) == true

    # The row came back exactly as the counting screen displayed it, untouched.
    def unchanged_on_screen?(entry)
      return false if entered?(entry) || !entry.key?(:original_counted_quantity)

      parse(entry[:original_counted_quantity]) == parse(entry[:counted_quantity])
    end

    def resolve_item(entry, by_id, by_product)
      if entry[:id].present?
        by_id.fetch(entry[:id].to_i) { raise InvalidEntry, t_error("unknown_row") }
      else
        product_id = entry[:product_id].to_i
        by_product[product_id] || @count.items.build(product_id: product_id).tap { |item| by_product[product_id] = item }
      end
    end

    def audit_change(item, quantity)
      { product_id: item.product_id,
        from: quantity_string(item.counted_quantity),
        from_source: item.quantity_source || (item.legacy_unverified? ? "legacy" : nil),
        to: quantity_string(quantity) }
    end

    def start_counting
      return false unless @count.draft?

      @count.status     = :in_progress
      @count.started_at = Time.current
      @count.created_by ||= @actor
      true
    end

    def parse(value)
      return nil if value.nil? || value.to_s.strip.empty?

      BigDecimal(value.to_s.strip)
    rescue ArgumentError, TypeError
      raise InvalidEntry, t_error("invalid_quantity", value: value.to_s.strip)
    end
  end
end
