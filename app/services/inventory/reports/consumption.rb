module Inventory
  module Reports
    # Consumption report: stock consumed per product and branch in a period —
    # stock-issue and laundry-consumption OUT movements, net of voided-issue
    # reversals. All figures come from Inventory::ConsumptionLedger, the same
    # definition Finance's branch profitability uses, aggregated in SQL. Each
    # row also names the warehouse(s) the stock was actually issued from in the
    # period (the movements' own warehouse — a fact of the transaction, never a
    # configured supply relationship); it does not change the quantities.
    class Consumption
      Row = Struct.new(:product, :branch, :issued_quantity, :reversed_quantity,
                       :net_quantity, :net_value, :source_warehouses, keyword_init: true)

      def initialize(business, warehouse_ids: nil, branch_id: nil, product_id: nil, from: nil, to: nil)
        @ledger = ConsumptionLedger.new(business,
                                        reasons:       ConsumptionLedger::ALL_CONSUMPTION,
                                        warehouse_ids: warehouse_ids,
                                        product_id:    product_id,
                                        branch_id:     branch_id.presence&.to_i,
                                        from:          Movements.parse_date(from),
                                        to:            Movements.parse_date(to))
        @business = business
      end

      def rows
        @rows ||= begin
          totals   = @ledger.totals_by_branch_product
          products = Product.where(id: totals.keys.map(&:last)).index_by(&:id)
          branches = @business.branches.where(id: totals.keys.map(&:first).compact).index_by(&:id)
          sources  = source_warehouses
          totals.map do |(branch_id, product_id), t|
            Row.new(product: products[product_id], branch: branches[branch_id],
                    issued_quantity: t[:issued], reversed_quantity: t[:reversed],
                    net_quantity: t[:quantity], net_value: t[:cost],
                    source_warehouses: sources[[ branch_id, product_id ]] || [])
          end.sort_by { |row| [ -row.net_value, row.product.name ] }
        end
      end

      def total_value    = rows.sum(&:net_value)
      def total_quantity = rows.sum(&:net_quantity)

      private

      # { [branch_id, product_id] => [Warehouse, …] } — where each row's
      # consumption left from, in one grouped query.
      def source_warehouses
        keys = @ledger.totals_by(Arel.sql(ConsumptionLedger::BRANCH_SQL), "inventory_movements.product_id",
                                 "inventory_movements.warehouse_id").keys
        warehouses = @business.warehouses.where(id: keys.map(&:last).uniq).index_by(&:id)
        keys.group_by { |branch_id, product_id, _| [ branch_id, product_id ] }
            .transform_values { |group| group.filter_map { |*, warehouse_id| warehouses[warehouse_id] }.sort_by(&:name) }
      end
    end
  end
end
