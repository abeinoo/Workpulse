module Api
  module V1
    # Goods receipts (read) — the Inventory → Goods Receipts list and receipt page.
    #
    # List: GoodsReceiptPolicy#index? over GoodsReceiptPolicy::Scope (the receipt
    # view permissions, each within its own warehouse scope). Page: looked up as
    # the web page does — through the view permissions OR any receipt operation's
    # own permission, each with its own warehouse scope
    # (Inventory::WarehousePermissions.lookup) — then GoodsReceiptPolicy#show?.
    # Another business's or an out-of-scope receipt is a 404. Amounts are the
    # page's own (items, total, settled / remaining, financial status); writes and
    # settlement history come in later slices through the existing services.
    class GoodsReceiptsController < BaseController
      standard_api_contract!

      RECEIVING_STATUSES = %w[received not_received not_receivable voided].freeze

      def index
        authorize GoodsReceipt, :index?
        approval  = params[:approval_status].presence
        receiving = params[:receiving_status].presence
        return bad_request if approval && !GoodsReceipt.approval_statuses.key?(approval)
        return bad_request if receiving && RECEIVING_STATUSES.exclude?(receiving)

        from = date_param(:date_from)
        to   = date_param(:date_to)
        return bad_request if from == :invalid || to == :invalid

        receipts = policy_scope(GoodsReceipt)
                   .for_warehouse(params[:warehouse_id]).for_supplier(params[:supplier_id])
                   .for_approval_status(approval).for_receiving_status(receiving)
                   .on_or_after(from).on_or_before(to)
                   .recent.includes(:supplier, :warehouse, :items)
        receipts, pagination = paginate_if_requested(receipts)
        receipts = receipts.to_a
        settled = GoodsReceipt.settled_amounts_for(receipts.map(&:id))

        render_api_success(receipts.map { summary(_1, settled.fetch(_1.id, 0)) },
                           meta: pagination ? { pagination: pagination } : {})
      end

      def show
        permissions = ::Inventory::WarehousePermissions.lookup(:goods_receipt, :show)
        receipt = GoodsReceiptPolicy::Scope.new(current_user, GoodsReceipt).resolve_for(permissions)
                                           .includes(:supplier, :warehouse, :created_by, :decided_by, :confirmed_by,
                                                     :voided_by, items: :product)
                                           .find(params[:id])
        authorize receipt
        render_api_success(detail(receipt))
      end

      private

      def bad_request = render_api_error(:bad_request, message: I18n.t("api.errors.bad_request"))

      def date_param(name)
        return nil if params[name].blank?

        Date.iso8601(params[name].to_s)
      rescue ArgumentError, Date::Error
        :invalid
      end

      def summary(receipt, settled_amount)
        total = receipt.items.sum(&:total_cost).to_d
        {
          id: receipt.id, receipt_number: receipt.receipt_number, received_on: receipt.received_on.iso8601,
          warehouse: { id: receipt.warehouse.id, name: receipt.warehouse.name },
          supplier: receipt.supplier && { id: receipt.supplier.id, name: receipt.supplier.name },
          status: receipt.status, approval_status: receipt.approval_status, receiving_status: receipt.receiving_status,
          total_value: total.to_s, settled_amount: settled_amount.to_d.to_s,
          remaining_amount: [ total - settled_amount.to_d, 0 ].max.to_s,
          voided_at: receipt.voided_at&.iso8601, created_at: receipt.created_at.iso8601
        }
      end

      def detail(receipt)
        summary(receipt, receipt.total_settled_amount).merge(
          notes: receipt.notes, funding_source_kind: receipt.funding_source_kind,
          purchase_request_id: receipt.purchase_request_id, financial_status: receipt.financial_status,
          created_by: person(receipt.created_by),
          decided_by: person(receipt.decided_by), decided_at: receipt.decided_at&.iso8601,
          rejection_reason: receipt.rejection_reason,
          confirmed_by: person(receipt.confirmed_by), confirmed_at: receipt.confirmed_at&.iso8601,
          voided_by: person(receipt.voided_by), void_reason: receipt.void_reason,
          items: receipt.items.sort_by(&:id).map do |item|
            { id: item.id, product: { id: item.product.id, name: item.product.name, sku: item.product.sku },
              quantity: item.quantity.to_d.to_s, unit_of_measure: item.unit_of_measure,
              unit_cost: item.unit_cost.to_d.to_s, total_cost: item.total_cost.to_d.to_s,
              entered_quantity: item.entered_quantity&.to_d&.to_s, entered_unit_cost: item.entered_unit_cost&.to_d&.to_s }
          end
        )
      end

      def person(user) = user && { id: user.id, full_name: user.full_name }
    end
  end
end
