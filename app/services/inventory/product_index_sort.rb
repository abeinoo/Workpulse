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

    def apply(products)
      case key
      when "name_desc"       then products.reorder(Arel.sql("products.name DESC, products.id DESC"))
      when "stock_asc"       then by_stock(products, "ASC")
      when "stock_desc"      then by_stock(products, "DESC")
      when "cost_asc"        then products.reorder(Arel.sql("products.average_cost_price ASC, #{TIE_BREAK}"))
      when "cost_desc"       then products.reorder(Arel.sql("products.average_cost_price DESC, #{TIE_BREAK}"))
      when "newest"          then products.reorder(Arel.sql("products.created_at DESC, #{TIE_BREAK}"))
      when "oldest"          then products.reorder(Arel.sql("products.created_at ASC, #{TIE_BREAK}"))
      when "low_stock_first" then low_stock_first(products)
      else                        products.reorder(Arel.sql(TIE_BREAK))
      end
    end

    TIE_BREAK = "products.name ASC, products.id ASC".freeze
    private_constant :TIE_BREAK

    private

    def by_stock(products, direction)
      totals = StockLevels.totals_relation(@business, warehouse_ids: @warehouse_ids)
      products.joins("LEFT JOIN (#{totals.to_sql}) product_stock_totals ON product_stock_totals.product_id = products.id")
              .reorder(Arel.sql("COALESCE(product_stock_totals.quantity, 0) #{direction}, #{TIE_BREAK}"))
    end

    def low_stock_first(products)
      return products.reorder(Arel.sql(TIE_BREAK)) if @low_stock_ids.empty?

      first = Product.sanitize_sql_array([ "CASE WHEN products.id IN (?) THEN 0 ELSE 1 END", @low_stock_ids ])
      products.reorder(Arel.sql("#{first}, #{TIE_BREAK}"))
    end
  end
end
