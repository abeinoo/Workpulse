module Inventory
  # Sort order of the Inventory Products index (Inventory::ProductsController#index).
  # Read-only: it only orders an already authorised, filtered product relation.
  #
  # The sort key comes from a fixed allow-list — never user-supplied SQL — and
  # every order ends in a deterministic tie-break (name, then id):
  #   name_asc / name_desc     product name
  #   stock_asc / stock_desc   on-hand stock as the list displays it: the same
  #                            StockLevels movements, warehouse scope and sum
  #   cost_asc / cost_desc     average cost — only when the viewer may see
  #                            product valuation; otherwise ignored (default)
  #   newest / oldest          creation time
  #   low_stock_first          the page's low-stock products (LowStockQuery) first
  class ProductIndexSort
    DEFAULT    = "name_asc".freeze
    COST_SORTS = %w[cost_asc cost_desc].freeze
    SORTS      = (%w[name_asc name_desc stock_asc stock_desc] + COST_SORTS + %w[newest oldest low_stock_first]).freeze

    attr_reader :key

    # requested            - params[:sort] (anything; unknown values fall back to DEFAULT)
    # valuation_visible    - whether the viewer may see average cost
    def self.resolve(requested, valuation_visible:)
      key = requested.to_s.presence_in(SORTS) || DEFAULT
      key = DEFAULT if COST_SORTS.include?(key) && !valuation_visible
      key
    end

    def self.options(valuation_visible:)
      valuation_visible ? SORTS : SORTS - COST_SORTS
    end

    # business       - the viewer's business (stock totals)
    # warehouse_ids  - the page's warehouse scope (nil = all), as for the stock column
    # low_stock_ids  - the page's low-stock product ids
    def initialize(key, business:, warehouse_ids:, low_stock_ids:)
      @key           = key
      @business      = business
      @warehouse_ids = warehouse_ids
      @low_stock_ids = low_stock_ids.to_a
    end

    # Each sort's ORDER BY: fixed SQL chosen by the allow-listed key — nothing
    # from the request is ever interpolated.
    TIE_BREAK = "products.name ASC, products.id ASC".freeze
    ORDERS = {
      "name_asc"   => TIE_BREAK,
      "name_desc"  => "products.name DESC, products.id DESC",
      "stock_asc"  => "COALESCE(product_stock_totals.quantity, 0) ASC, #{TIE_BREAK}",
      "stock_desc" => "COALESCE(product_stock_totals.quantity, 0) DESC, #{TIE_BREAK}",
      "cost_asc"   => "products.average_cost_price ASC, #{TIE_BREAK}",
      "cost_desc"  => "products.average_cost_price DESC, #{TIE_BREAK}",
      "newest"     => "products.created_at DESC, #{TIE_BREAK}",
      "oldest"     => "products.created_at ASC, #{TIE_BREAK}"
    }.transform_values(&:freeze).freeze
    private_constant :TIE_BREAK, :ORDERS

    def apply(products)
      return low_stock_first(products) if key == "low_stock_first"

      products = with_stock_totals(products) if key.start_with?("stock_")
      products.reorder(Arel.sql(ORDERS.fetch(key, TIE_BREAK)))
    end

    private

    def with_stock_totals(products)
      totals = StockLevels.totals_relation(@business, warehouse_ids: @warehouse_ids)
      products.joins("LEFT JOIN (#{totals.to_sql}) product_stock_totals ON product_stock_totals.product_id = products.id")
    end

    def low_stock_first(products)
      return products.reorder(Arel.sql(TIE_BREAK)) if @low_stock_ids.empty?

      first = Product.sanitize_sql_array([ "CASE WHEN products.id IN (?) THEN 0 ELSE 1 END", @low_stock_ids ])
      products.reorder(Arel.sql("#{first}, #{TIE_BREAK}"))
    end
  end
end
