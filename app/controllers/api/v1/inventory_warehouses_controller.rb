module Api
  module V1
    # Inventory warehouses (read) — the Inventory → Warehouses list and page.
    # WarehousePolicy#index? / #show? (view_warehouses or manage_inventory) over
    # WarehousePolicy::CatalogScope: operational warehouses of the caller's
    # business within that permission's own warehouse scope; any other id is 404.
    # The location shown is the associated location once the D1 switch is on,
    # the legacy owning branch until then (as on the web list).
    class InventoryWarehousesController < BaseController
      standard_api_contract!

      def index
        authorize Warehouse, :index?
        render_api_success(scope.includes(location_association).ordered.map { serialize(_1) })
      end

      def show
        warehouse = scope.includes(location_association).find(params[:id])
        authorize warehouse
        render_api_success(serialize(warehouse))
      end

      private

      def scope = policy_scope(Warehouse, policy_scope_class: WarehousePolicy::CatalogScope)

      def location_association
        ::Inventory::LocationAssociationReads.enabled? ? :associated_branch : :branch
      end

      def serialize(warehouse)
        location = warehouse.public_send(location_association)
        {
          id: warehouse.id, name: warehouse.name, description: warehouse.description,
          status: warehouse.status, kind: warehouse.kind,
          location: location && { id: location.id, name: location.name },
          updated_at: warehouse.updated_at.iso8601
        }
      end
    end
  end
end
