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
    # page's own (items, total, settled / remaining, financial status).
    #
    # Lifecycle (the web actions, unchanged): each looks the receipt up through
    # its own operation's permissions (as the web controller), authorizes the
    # matching GoodsReceiptPolicy rule and calls the existing service by id —
    # GoodsReceiptApproval (submit / approve / reject; self-approval and warehouse
    # reach re-checked there), GoodsReceiptConfirmationService (confirm: posts the
    # stock) and GoodsReceiptVoider (void; cancel with the create permissions). A
    # refused transition is 422 with the service's message.
    #
    # Drafts (create / update): built and saved as the web form does —
    # GoodsReceiptPolicy#create? / #update?, the warehouse inside the create
    # permissions' own scope, a linked purchase request the caller may receive
    # against (PurchaseRequestPolicy.receivable_request + #create_goods_receipt?),
    # then Inventory::GoodsReceiptDraftService (warehouse reach re-checked, the
    # actor's own custody account for employee custody, audited). Invoice files
    # are attached on the web form for now.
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
        receipt = find_for(:show)
        authorize receipt
        render_api_success(detail(reloaded(receipt.id)))
      end

      def create
        receipt = current_user.business.goods_receipts.build(receipt_params)
        receipt.created_by = current_user
        authorize receipt
        save_draft(receipt, status: :created)
      end

      def update
        receipt = find_for(:create)
        authorize receipt
        receipt.assign_attributes(receipt_params)
        save_draft(receipt)
      end

      def submit
        transition(:create, :submit_for_approval?) do |receipt|
          ::Inventory::GoodsReceiptApproval.new(goods_receipt_id: receipt.id, actor: current_user).submit!
        end
      end

      def approve
        transition(:approve, :approve?) do |receipt|
          ::Inventory::GoodsReceiptApproval.new(goods_receipt_id: receipt.id, actor: current_user).approve!
        end
      end

      def reject
        transition(:approve, :reject?) do |receipt|
          ::Inventory::GoodsReceiptApproval.new(goods_receipt_id: receipt.id, actor: current_user)
                                           .reject!(reason: params[:rejection_reason])
        end
      end

      def confirm
        transition(:confirm, :confirm?) do |receipt|
          ::Inventory::GoodsReceiptConfirmationService.new(goods_receipt_id: receipt.id, actor: current_user).call
        end
      end

      def void
        transition(:void, :void?) do |receipt|
          ::Inventory::GoodsReceiptVoider.new(goods_receipt_id: receipt.id, actor: current_user, reason: params[:void_reason]).call
        end
      end

      def cancel
        transition(:create, :cancel?) do |receipt|
          ::Inventory::GoodsReceiptVoider.new(goods_receipt_id: receipt.id, actor: current_user, reason: params[:cancellation_reason],
                                              permissions: ::Inventory::WarehousePermissions::RECEIPTS[:create]).call
        end
      end

      private

      def receipt_params
        params.require(:goods_receipt).permit(
          :warehouse_id, :supplier_id, :received_on, :notes, :funding_source_kind, :purchase_request_id,
          items_attributes: %i[id product_id quantity unit_cost purchase_request_item_id _destroy]
        )
      end

      def save_draft(receipt, status: :ok)
        return render_validation_errors(receipt.tap(&:validate)) if receipt.warehouse_id.blank?

        reach = current_user.inventory_warehouse_ids(*::Inventory::WarehousePermissions::RECEIPTS[:create])
        raise Pundit::NotAuthorizedError unless reach.nil? || reach.include?(receipt.warehouse_id)

        if receipt.purchase_request_id.present? && (receipt.new_record? || receipt.will_save_change_to_purchase_request_id?)
          purchase_request = PurchaseRequestPolicy.receivable_request(current_user, receipt.purchase_request_id)
          raise Pundit::NotAuthorizedError unless purchase_request

          authorize purchase_request, :create_goods_receipt?
        end

        result = ::Inventory::GoodsReceiptDraftService.new(receipt, actor: current_user).call
        return render_validation_errors(result.receipt) unless result.ok?

        render_api_success(detail(reloaded(result.receipt.id)), status: status)
      end

      def find_for(operation)
        permissions = ::Inventory::WarehousePermissions.lookup(:goods_receipt, operation)
        GoodsReceiptPolicy::Scope.new(current_user, GoodsReceipt).resolve_for(permissions).find(params[:id])
      end

      def transition(operation, rule)
        receipt = find_for(operation)
        authorize receipt, rule
        result = yield receipt
        return render_api_error(:business_rule_violation, message: result.error.presence || I18n.t("api.errors.business_rule_violation")) unless result.ok?

        render_api_success(detail(reloaded(receipt.id)))
      end

      def reloaded(id)
        GoodsReceipt.includes(:supplier, :warehouse, :created_by, :decided_by, :confirmed_by, :voided_by, items: :product).find(id)
      end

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
