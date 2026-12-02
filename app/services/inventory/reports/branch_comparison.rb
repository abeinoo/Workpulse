module Inventory
  module Reports
    # Branch comparison for ONE product — reporting layer only; it reads the
    # posted movement ledger and never changes stock ownership.
    #
    # Stock is owned by WAREHOUSES. Every branch owns its own branch warehouse
    # (Warehouse.branch_id, 2026-12-02); central warehouses belong to no branch.
    # Replenishment is recorded by Stock Transfers (never consumption) and
    # consumption by Stock Issues / laundry batches, attributed to the branch
    # recorded on the transaction (ConsumptionLedger::BRANCH_SQL). There is no
    # configured or inferred "supplying warehouse" any more.
    #
    #   BranchRow    — one per branch that consumed the product or owns a
    #                  warehouse in scope: its consumption (ConsumptionLedger —
    #                  issues net of voided-issue reversals, wherever issued
    #                  from), its OWN warehouse and that warehouse's stock, and
    #                  coverage = own stock ÷ average daily consumption issued
    #                  FROM that own warehouse (numerator and denominator are the
    #                  same warehouse; days counted from the warehouse's creation
    #                  when it is younger than the period). Central stock is never
    #                  put on a branch row.
    #   UnallocatedRow — consumption attributed to NO branch (a central Stock
    #                  Issue marked Unallocated, or recorded before attribution
    #                  rules). Its own line (never ranked as a branch), included in
    #                  the total and the shares; shown only without a branch filter.
    #   WarehouseRow — one per warehouse, stock shown ONCE: opening balance +
    #                  receipts + transfers in + adjustments in − consumption
    #                  − transfers out − adjustments out ± reversals = closing,
    #                  all SQL-aggregated from the ledger; closing is checked
    #                  against StockLevels (the Current Stock figure). Its owner
    #                  is the branch for a branch warehouse, none for central.
    #                  Coverage = stock ÷ average daily outflow: consumption for a
    #                  branch warehouse; consumption + transfers out (distribution)
    #                  for a central or unclassified one.
    class BranchComparison
      DEFAULT_PERIOD_DAYS = 30
      SIGNED = "CASE WHEN inventory_movements.direction = 'in' " \
               "THEN inventory_movements.quantity ELSE -inventory_movements.quantity END".freeze

      BranchRow = Struct.new(:branch, :warehouse, :warehouse_stock, :issued, :reversed,
                             :net_consumption, :consumption_value, :share, :avg_daily_consumption,
                             :own_warehouse_consumption, :coverage_days, :last_consumed_on, keyword_init: true) do
        def consuming? = net_consumption.positive?
      end

      UnallocatedRow = Struct.new(:issued, :reversed, :net_consumption, :consumption_value, :share,
                                  :avg_daily_consumption, :last_consumed_on, keyword_init: true)

      WarehouseRow = Struct.new(:warehouse, :owner, :opening, :receipts, :transfers_in, :transfers_out,
                                :adjustments_in, :adjustments_out, :consumption, :reversals, :closing,
                                :current_stock, :unit_cost, :stock_value, :avg_daily_consumption,
                                :avg_daily_outflow, :coverage_days, :last_movement_on, keyword_init: true) do
        def central? = owner.nil?
        # Only meaningful when the period ends today or later.
        def reconciles? = closing == current_stock
      end

      attr_reader :product, :from, :to

      def initialize(business, product_id:, warehouse_ids: nil, branch_id: nil, from: nil, to: nil, today: nil)
        @business      = business
        @warehouse_ids = warehouse_ids
        @branch_id     = branch_id.presence&.to_i
        @today         = today || BusinessDay.current(context: business)
        @to            = Movements.parse_date(to) || @today
        @from          = Movements.parse_date(from) || (@to - (DEFAULT_PERIOD_DAYS - 1))
        @product       = product_id.present? ? business.products.find_by(id: product_id) : nil
      end

      def ready?      = product.present?
      def period_days = [ (@to - @from).to_i + 1, 1 ].max
      def period_includes_today? = @to >= @today

      # ── Branches ──────────────────────────────────────────────────────────
      def branch_rows
        return [] unless ready?

        @branch_rows ||= begin
          totals = branch_totals
          last   = branch_last_consumed
          ids    = (own_warehouses.keys + totals.keys.compact).uniq
          ids    = ids.select { |id| id == @branch_id } if @branch_id
          total  = consumption_total(ids)

          ids.filter_map do |branch_id|
            branch = branches[branch_id] or next
            t      = totals[branch_id] || { issued: 0, reversed: 0, quantity: 0, cost: 0 }
            own    = own_warehouses[branch_id]
            stock  = own ? (current_stock[own.id] || 0) : nil
            used   = own ? (by_branch_warehouse.dig([ branch_id, own.id ], :quantity) || 0) : 0
            daily_own = own ? used / days_for(own) : 0

            BranchRow.new(
              branch: branch, warehouse: own, warehouse_stock: stock,
              issued: t[:issued], reversed: t[:reversed],
              net_consumption: t[:quantity], consumption_value: t[:cost],
              share: total.positive? ? t[:quantity] / total * 100 : 0,
              avg_daily_consumption: t[:quantity] / period_days,
              own_warehouse_consumption: used,
              coverage_days: daily_own.positive? ? stock / daily_own : nil,
              last_consumed_on: last[branch_id]
            )
          end.sort_by { |row| [ -row.net_consumption, row.branch.name ] }
        end
      end

      # ── Warehouses (stock shown once) ─────────────────────────────────────
      def warehouse_rows
        return [] unless ready?

        @warehouse_rows ||= begin
          opening = scoped_movements.where("inventory_movements.occurred_on < ?", @from)
                                    .group(:warehouse_id).sum(Arel.sql(SIGNED))
          flows   = period_flows
          last    = scoped_movements.group(:warehouse_id).maximum(:occurred_on)
          unit    = product.average_cost_price
          ids     = (opening.keys + flows.keys.map(&:first) + current_stock.keys).uniq
          ids    &= @warehouse_ids if @warehouse_ids

          warehouses.select { |w| ids.include?(w.id) }.map do |warehouse|
            id = warehouse.id
            f  = ->(bucket) { flows[[ id, bucket ]] || 0 }
            closing = (opening[id] || 0) + f.(:receipts) + f.(:transfers_in) + f.(:adjustments_in) -
                      f.(:consumption) - f.(:transfers_out) - f.(:adjustments_out) + f.(:reversals)
            stock   = current_stock[id] || 0
            days    = days_for(warehouse)
            used    = f.(:consumption) - consumption_reversals_for(id)
            outflow = warehouse.kind_branch? ? used : used + f.(:transfers_out)
            daily_outflow = outflow / days
            WarehouseRow.new(
              warehouse: warehouse, owner: warehouse.owning_branch,
              opening: opening[id] || 0, receipts: f.(:receipts),
              transfers_in: f.(:transfers_in), transfers_out: f.(:transfers_out),
              adjustments_in: f.(:adjustments_in), adjustments_out: f.(:adjustments_out),
              consumption: f.(:consumption), reversals: f.(:reversals), closing: closing,
              current_stock: stock, unit_cost: unit, stock_value: stock * unit,
              avg_daily_consumption: used / days, avg_daily_outflow: daily_outflow,
              coverage_days: daily_outflow.positive? ? stock / daily_outflow : nil,
              last_movement_on: last[id]
            )
          end
        end
      end

      # ── Summary (factual, no ranking language) ────────────────────────────
      def total_stock       = warehouse_rows.sum(&:current_stock)
      def total_value       = warehouse_rows.sum(&:stock_value)
      def total_consumption = branch_rows.sum(&:net_consumption) + (unallocated_row&.net_consumption || 0)

      # Central-warehouse consumption (no branch), or nil when there is none or
      # a branch filter is applied.
      def unallocated_row
        return nil unless ready? && @branch_id.nil?

        @unallocated_row ||= begin
          t = branch_totals[nil]
          if t && (t[:issued].nonzero? || t[:reversed].nonzero?)
            ids   = (own_warehouses.keys + branch_totals.keys.compact).uniq
            total = consumption_total(ids)
            UnallocatedRow.new(issued: t[:issued], reversed: t[:reversed], net_consumption: t[:quantity],
                               consumption_value: t[:cost], share: total.positive? ? t[:quantity] / total * 100 : 0,
                               avg_daily_consumption: t[:quantity] / period_days,
                               last_consumed_on: branch_last_consumed[nil])
          end
        end
      end
      def consuming_rows    = branch_rows.select(&:consuming?)
      def highest_branch    = consuming_rows.max_by(&:net_consumption)
      def lowest_branch     = consuming_rows.min_by(&:net_consumption)
      def consuming_branch_count = consuming_rows.map(&:branch).uniq.size

      # Branches offered in the branch filter (Inventory::ReportBranches): those
      # owning a warehouse this user may see, and those consumption in those
      # warehouses is attributed to.
      def selectable_branches = report_branches.branches

      # Drill-down: the Stock Movement report's own query (same window
      # balances) narrowed to this product + branch + period.
      def movements_for(branch_id)
        Movements.new(@business, warehouse_ids: @warehouse_ids, product_id: product.id,
                                 branch_id: branch_id, from: @from, to: @to)
      end

      private

      # { branch_id (nil = unallocated) => { issued:, reversed:, quantity:, cost: } }
      def branch_totals
        @branch_totals ||= consumption_ledger.totals_by(Arel.sql(ConsumptionLedger::BRANCH_SQL))
      end

      def branch_last_consumed
        @branch_last_consumed ||= consumption_ledger.last_consumed_by(Arel.sql(ConsumptionLedger::BRANCH_SQL))
      end

      # The quantity the shares are taken of: the branches shown, plus the
      # unallocated consumption when it is shown (no branch filter).
      def consumption_total(branch_ids)
        total = branch_ids.sum { |id| branch_totals.dig(id, :quantity) || 0 }
        @branch_id.nil? ? total + (branch_totals.dig(nil, :quantity) || 0) : total
      end

      def consumption_ledger
        @consumption_ledger ||= ConsumptionLedger.new(@business, reasons: ConsumptionLedger::ALL_CONSUMPTION,
                                                                 product_id: product.id, warehouse_ids: @warehouse_ids,
                                                                 from: @from, to: @to)
      end

      def report_branches
        @report_branches ||= ReportBranches.new(@business, warehouse_ids: @warehouse_ids)
      end

      def branches
        @branches ||= @business.branches.where(id: own_warehouses.keys + branch_totals.keys.compact).index_by(&:id)
      end

      # { branch_id => its own branch Warehouse } within the user's warehouses.
      def own_warehouses
        @own_warehouses ||= warehouses.select(&:kind_branch?).reject { |w| w.branch_id.nil? }.index_by(&:branch_id)
      end

      # { [branch_id, warehouse_id] => totals } — consumption by where it was issued from.
      def by_branch_warehouse
        @by_branch_warehouse ||= consumption_ledger.totals_by_branch_warehouse
      end

      # The days a warehouse's averages are taken over: the period, or — for a
      # warehouse that came into use inside it — only the days since then, so a
      # new branch warehouse's rate is not understated. "Came into use" is the
      # earlier of its creation and its first ledger movement (any product).
      def days_for(warehouse)
        created = warehouse.created_at&.in_time_zone&.to_date
        began   = [ created, first_movement_on[warehouse.id] ].compact.min
        start   = began && began > @from ? began : @from
        [ (@to - start).to_i + 1, 1 ].max
      end

      # { warehouse_id => first occurred_on } over every product, one query.
      def first_movement_on
        @first_movement_on ||= InventoryMovement.where(business_id: @business.id, warehouse_id: warehouses.map(&:id))
                                                .group(:warehouse_id).minimum(:occurred_on)
      end

      def warehouses
        @warehouses ||= begin
          rel = @business.warehouses.operational.ordered.includes(:branch)
          (@warehouse_ids ? rel.where(id: @warehouse_ids) : rel).to_a
        end
      end


      # Warehouse stock from the ledger — the same StockLevels figure the
      # Current Stock report shows.
      def current_stock
        @current_stock ||= StockLevels.new(product).by_warehouse
      end

      def scoped_movements
        rel = InventoryMovement.where(business_id: @business.id, product_id: product.id)
        @warehouse_ids ? rel.where(warehouse_id: @warehouse_ids) : rel
      end

      # { [warehouse_id, bucket] => positive quantity in the period }. Reversals
      # are kept as their own signed bucket (the ± term of the reconciliation).
      def period_flows
        scoped_movements.where(occurred_on: @from..@to)
                        .group(:warehouse_id, :reason, :direction).sum(:quantity)
                        .each_with_object(Hash.new(0)) do |((warehouse_id, reason, direction), qty), acc|
          bucket = case reason
          when "goods_receipt" then :receipts
          # A dispatched quantity returned to its source from transit (the
          # resolution of a transfer discrepancy) comes back IN to that
          # warehouse like a transfer in — without it the source's closing
          # would not reconcile with Current Stock. transit_in / transit_out /
          # transfer_loss only ever touch the transit warehouse, which is never
          # an operational row.
          when "transfer_in", "transfer_return" then :transfers_in
          when "transfer_out" then :transfers_out
          when "adjustment", "opening_balance" then direction == "in" ? :adjustments_in : :adjustments_out
          when "stock_issue", "laundry_consumption" then :consumption
          when "reversal" then :reversals
          end
          next unless bucket

          acc[[ warehouse_id, bucket ]] += bucket == :reversals && direction == "out" ? -qty : qty
        end
      end

      # Consumption reversed (voided issues) per warehouse in the period — from
      # the same ConsumptionLedger, so warehouse net consumption = Σ branch rows.
      def consumption_reversals_for(warehouse_id)
        @consumption_reversals ||= consumption_ledger.totals_by("inventory_movements.warehouse_id")
        @consumption_reversals.dig(warehouse_id, :reversed) || 0
      end
    end
  end
end
