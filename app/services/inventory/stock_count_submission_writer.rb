module Inventory
  # The one writer of physical counts on a stock count (the counting screen's
  # auto-save — Inventory::StockCountSubmitter — and the count sheet form / CSV
  # import — Inventory::StockCountRecorder). For each row it appends a
  # StockCountSubmission and mirrors it on the StockCountItem (the current
  # count, which completion and approval read):
  #
  #   submitted_at     = server time, taken AFTER the baseline lock below
  #   system_quantity  = the warehouse's ledger on-hand at that point
  #   ledger_position  = id of the last movement of the product in the
  #                      warehouse included in it
  #   difference       = counted − system_quantity, fixed from then on
  #
  # Baseline ordering. Every ledger writer (issues, receipts, transfers and
  # their transit legs, adjustments, voids, laundry consumption) locks the
  # Product rows FOR UPDATE, in id order, before inserting movements, and holds
  # the lock to commit. The baseline is read under FOR KEY SHARE on the same
  # Product rows (also in id order), which conflicts only with FOR UPDATE: the
  # read waits for a movement still being written to commit, and a movement
  # that starts later waits for this short transaction. So each movement is
  # unambiguously before the submission (included, id <= ledger_position) or
  # after it (excluded) — never half-seen — and a product's movement ids are in
  # commit order, which is what lets ledger_position reconstruct the baseline
  # (StockCountSubmission#reconstructed_system_quantity). FOR KEY SHARE does not
  # conflict with ordinary product edits, and nothing is held once the
  # submission commits: movements are never blocked by an open count.
  #
  # Callers hold the count row lock (FOR SHARE or FOR UPDATE, see
  # StockCountService) and, for a single row, the item row lock — lock order is
  # always count → item → product, the same as the approval
  # (count → products via AdjustmentPoster), so no cycle with any ledger writer.
  class StockCountSubmissionWriter
    Row = Struct.new(:item, :quantity, keyword_init: true)

    def initialize(count:, actor:, source:)
      @count  = count
      @actor  = actor
      @source = source.to_s
    end

    # rows: [Row]; returns the new submissions, in row order. Raises
    # ActiveRecord::RecordInvalid (a refused quantity) — the caller rolls back.
    def write!(rows, client_request_id: nil)
      return [] if rows.empty?

      product_ids = rows.map { |row| row.item.product_id }.uniq
      lock_products_for_baseline!(product_ids)
      submitted_at = Time.current
      baselines    = baselines_for(product_ids)
      revisions    = current_revisions(rows.map(&:item).select(&:persisted?).map(&:id))

      rows.map do |row|
        on_hand, position = baselines.fetch(row.item.product_id, [ 0.to_d, nil ])
        write_row!(row, on_hand, position, submitted_at, revisions, client_request_id)
      end
    end

    private

    def write_row!(row, on_hand, position, submitted_at, revisions, client_request_id)
      item            = row.item
      previous_qty    = item.counted_quantity
      previous_source = item.quantity_source || (item.legacy_unverified? ? "legacy" : nil)
      kind            = item.physical? ? "recount" : "count"

      item.legacy_counted_quantity = item.counted_quantity if item.legacy_unverified?
      item.assign_attributes(counted_quantity: row.quantity, counted_at: submitted_at, baseline_at: submitted_at,
                             system_quantity: on_hand, quantity_source: "physical")
      item.save!

      # Loaded records (not ids), so the required-association checks run no
      # query per row: the count's business and warehouse are loaded once,
      # the item's product by the caller (one query for the whole sheet).
      StockCountSubmission.create!(
        business: @count.business, stock_count: @count, stock_count_item: item,
        product: item.product, warehouse: @count.warehouse, submitted_by: @actor,
        revision: revisions.fetch(item.id, 0) + 1, kind: kind, source: @source,
        counted_quantity: item.counted_quantity, system_quantity: item.system_quantity,
        difference: item.difference, ledger_position: position, submitted_at: submitted_at,
        previous_quantity: previous_qty, previous_source: previous_source,
        client_request_id: client_request_id.presence
      )
    end

    def lock_products_for_baseline!(product_ids)
      Product.where(id: product_ids.sort).order(:id).lock("FOR KEY SHARE").pluck(:id)
    end

    # { product_id => [on_hand, last movement id] } in the count's warehouse,
    # read under the baseline locks.
    def baselines_for(product_ids)
      InventoryMovement.where(warehouse_id: @count.warehouse_id, product_id: product_ids)
                       .group(:product_id)
                       .pluck(:product_id, Arel.sql(StockLevels::SIGNED_SUM), Arel.sql("MAX(inventory_movements.id)"))
                       .to_h { |product_id, on_hand, position| [ product_id, [ on_hand.to_d, position ] ] }
    end

    def current_revisions(item_ids)
      return {} if item_ids.empty?

      StockCountSubmission.where(stock_count_item_id: item_ids).group(:stock_count_item_id).maximum(:revision)
    end
  end
end
