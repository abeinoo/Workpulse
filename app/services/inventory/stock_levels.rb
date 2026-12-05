module Inventory
  # Derives on-hand stock for a product from the immutable movement ledger.
  # Stock is never stored on the product — it is always SUM(in) - SUM(out).
  class StockLevels
    # Signed quantity of one movement (+in / −out) and its sum — the one
    # definition of on-hand stock.
    SIGNED     = "CASE WHEN direction = 'in' THEN quantity ELSE -quantity END".freeze
    SIGNED_SUM = "COALESCE(SUM(#{SIGNED}), 0)".freeze

    def initialize(product)
      @product = product
    end

    # Total on-hand across every warehouse.
    def total
      @product.inventory_movements.pick(Arel.sql(SIGNED_SUM)) || 0
    end

    # On-hand in a single warehouse (accepts a Warehouse or its id).
    def in_warehouse(warehouse)
      warehouse_id = warehouse.respond_to?(:id) ? warehouse.id : warehouse
      @product.inventory_movements
              .where(warehouse_id: warehouse_id)
              .pick(Arel.sql(SIGNED_SUM)) || 0
    end

    # { warehouse_id => on_hand } for every warehouse this product has moved through.
    def by_warehouse
      @product.inventory_movements
              .group(:warehouse_id)
              .sum(Arel.sql(SIGNED))
    end

    # Class helper: on-hand for many products at once.
    # Returns { product_id => on_hand }. Avoids N+1 on index/report pages.
    # Pass warehouse_ids to restrict to a subset (e.g. a warehouse-scoped user);
    # nil means all warehouses.
    def self.totals_for(business, warehouse_ids: nil)
      movements_for(business, warehouse_ids).group(:product_id)
                                             .sum(Arel.sql(SIGNED))
    end

    # The same totals as a relation (product_id, quantity) — for joining into
    # a product query, e.g. to sort a list by the stock it displays from
    # totals_for. Same movements, same warehouse scope, same signed sum.
    def self.totals_relation(business, warehouse_ids: nil)
      movements_for(business, warehouse_ids).group(:product_id)
                                             .select(:product_id, Arel.sql("SUM(#{SIGNED}) AS quantity"))
    end

    def self.movements_for(business, warehouse_ids)
      relation = InventoryMovement.for_business(business)
      warehouse_ids ? relation.where(warehouse_id: warehouse_ids) : relation
    end
    private_class_method :movements_for
  end
end
