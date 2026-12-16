module Api
  module V1
    # Inventory reports (read) — starting with Current Stock: on-hand, last cost
    # and stock value per tracked product from the movement ledger
    # (Inventory::Reports::CurrentStock, the web report's service). Gate:
    # InventoryReportPolicy#access? (view_inventory_reports); warehouses: that
    # permission's own warehouse scope, optionally narrowed by warehouse_id (a
    # warehouse outside it gives no rows, as on the web report).
    class InventoryReportsController < BaseController
      standard_api_contract!

      def current_stock
        authorize :inventory_report, :access?
        stock_status = params[:stock_status].presence
        if stock_status && ::Inventory::Reports::CurrentStock::STOCK_STATUSES.exclude?(stock_status)
          return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request"))
        end

        report = ::Inventory::Reports::CurrentStock.new(current_user.business, warehouse_ids: effective_warehouse_ids,
                                                                               stock_status: stock_status)
        rows = report.rows
        render_api_success(
          rows.map do |row|
            { product: { id: row.product.id, name: row.product.name, sku: row.product.sku },
              on_hand: row.on_hand.to_d.to_s, last_cost: row.last_cost&.to_d&.to_s,
              unit_cost: row.unit_cost&.to_d&.to_s, stock_value: row.stock_value.to_d.to_s }
          end,
          meta: { total_value: report.total_value.to_d.to_s, out_of_stock_count: report.out_of_stock_count }
        )
      end

      private

      # nil = every warehouse (the owner); a warehouse_id outside the reach gives [] (no rows).
      def effective_warehouse_ids
        allowed  = current_user.inventory_warehouse_ids(*::Inventory::WarehousePermissions::REPORTS)
        selected = params[:warehouse_id].presence
        return allowed unless selected

        chosen = [ selected.to_i ]
        allowed ? (chosen & allowed) : chosen
      end
    end
  end
end
