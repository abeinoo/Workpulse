module Api
  module V1
    # Inventory catalogue reference lists (read): brands and product categories —
    # the Products filters and Inventory → Settings lists. BrandPolicy /
    # ProductCategoryPolicy#index? (view_products or manage_inventory); the
    # caller's business only.
    class InventoryCatalogueController < BaseController
      standard_api_contract!

      def brands
        authorize Brand, :index?
        render_api_success(policy_scope(Brand).ordered.map { { id: _1.id, name: _1.name } })
      end

      def product_categories
        authorize ProductCategory, :index?
        categories = policy_scope(ProductCategory).ordered
        categories = categories.active unless params[:include_inactive] == "true"
        render_api_success(categories.map { { id: _1.id, name: _1.name, description: _1.description, active: _1.active } })
      end
    end
  end
end
