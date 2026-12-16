module Api
  module V1
    # Inventory products (read) — the Inventory → Products list and product page.
    #
    # Gate: ProductPolicy#index? / #show? (view_products or manage_inventory);
    # products of the caller's business. The figures follow the web screens:
    # * list: on-hand stock within the viewer's Products warehouse reach
    #   (WarehousePermissions::PRODUCT_STOCK), or within one reachable
    #   `warehouse_id` (any other warehouse is 403); products excluded from that
    #   context are not listed (Product.not_excluded_from);
    # * cost / last purchase price, stock per warehouse and stock value only with
    #   stock valuation (view_stock_valuation or manage_inventory), stock within
    #   that permission's own warehouse reach.
    class InventoryProductsController < BaseController
      standard_api_contract!

      STATUSES = %w[active archived all].freeze

      def index
        authorize Product, :index?
        status = params[:status].presence || "active"
        return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request")) unless STATUSES.include?(status)

        warehouse_ids = list_warehouse_ids
        products = policy_scope(Product).not_excluded_from(warehouse_ids)
        products = status == "all" ? products : products.public_send(status)
        products = catalogue_filters(products).ordered.includes(:brand, :product_category, :product_barcodes)
        products, pagination = paginate_if_requested(products)
        products = products.to_a

        totals = ::Inventory::StockLevels.totals_for(current_user.business, warehouse_ids: warehouse_ids)
        render_api_success(products.map { serialize(_1).merge(on_hand: totals.fetch(_1.id, 0).to_d.to_s) },
                           meta: pagination ? { pagination: pagination } : {})
      end

      def show
        product = policy_scope(Product).includes(:brand, :product_category, :product_barcodes).find(params[:id])
        authorize product
        data = serialize(product)
        data = data.merge(valuation(product)) if valuation_visible?
        render_api_success(data)
      end

      private

      # nil = every warehouse (the owner); otherwise the Products reach, or the one
      # requested warehouse inside it.
      def list_warehouse_ids
        reach = current_user.inventory_warehouse_ids(*::Inventory::WarehousePermissions::PRODUCT_STOCK)
        return reach if params[:warehouse_id].blank?

        reachable = current_user.business.warehouses.operational.active
        reachable = reachable.where(id: reach) if reach
        warehouse = reachable.find_by(id: params[:warehouse_id])
        raise Pundit::NotAuthorizedError unless warehouse

        [ warehouse.id ]
      end

      # Brand, category and text / barcode search: name, SKU or any barcode (the web list's filters).
      def catalogue_filters(products)
        products = products.where(brand_id: params[:brand_id])               if params[:brand_id].present?
        products = products.where(product_category_id: params[:category_id]) if params[:category_id].present?
        return products if params[:q].blank?

        products.where(
          "LOWER(products.name) LIKE :t OR LOWER(products.sku) LIKE :t OR " \
          "EXISTS (SELECT 1 FROM product_barcodes pb2 WHERE pb2.product_id = products.id AND LOWER(pb2.barcode) LIKE :t)",
          t: "%#{ActiveRecord::Base.sanitize_sql_like(ProductBarcode.normalize(params[:q]).to_s.downcase)}%"
        )
      end

      def valuation_visible?
        ::Inventory::WarehousePermissions::STOCK_VALUATION.any? { current_user.can?(_1) }
      end

      # The product page's valuation block: stock per operational warehouse in the
      # valuation reach; stock in transit only for a viewer of every warehouse.
      def valuation(product)
        reach      = current_user.inventory_warehouse_ids(*::Inventory::WarehousePermissions::STOCK_VALUATION)
        warehouses = current_user.business.warehouses.operational.ordered.index_by(&:id)
        by_warehouse = ::Inventory::StockLevels.new(product).by_warehouse
        visible = by_warehouse.slice(*warehouses.keys)
        visible = visible.slice(*reach) if reach
        transit = ::Inventory::TransitWarehouse.find_for(current_user.business) if reach.nil?
        in_transit = transit ? by_warehouse[transit.id].to_d : 0.to_d
        total = visible.values.sum(0.to_d) + in_transit

        {
          average_cost_price: product.average_cost_price.to_d.to_s,
          last_purchase_price: product.last_purchase_price&.to_d&.to_s,
          stock_by_warehouse: visible.map { |id, qty| { warehouse: { id: id, name: warehouses[id].name }, quantity: qty.to_d.to_s } },
          in_transit: in_transit.to_s,
          on_hand: total.to_s,
          stock_value: (total * product.average_cost_price).to_d.to_s
        }
      end

      def serialize(product)
        {
          id: product.id, name: product.name, sku: product.sku, active: product.active,
          track_inventory: product.track_inventory, unit_of_measure: product.unit_of_measure,
          measure_amount: product.measure_amount&.to_d&.to_s,
          brand: product.brand && { id: product.brand.id, name: product.brand.name },
          category: product.product_category && { id: product.product_category.id, name: product.product_category.name },
          barcodes: product.product_barcodes.sort_by { [ _1.is_primary ? 0 : 1, _1.id ] }
                           .map { { barcode: _1.barcode, primary: _1.is_primary } },
          archived_at: product.archived_at&.iso8601, updated_at: product.updated_at.iso8601
        }
      end
    end
  end
end
