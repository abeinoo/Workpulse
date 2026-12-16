class Inventory::GoodsReceiptsController < Inventory::BaseController
  # ?supplier_id= value for "receive the request lines without a supplier".
  RECEIPT_NO_SUPPLIER = "none".freeze
  # A request being received: its lines with what each has received so far
  # (PurchaseRequestItem#received_quantity reads loaded receipt lines) — never
  # one query per line.
  RECEIVING_INCLUDES = [ :warehouse, :responsible_employee,
                         { items: [ :product, :supplier, { goods_receipt_items: :goods_receipt } ] } ].freeze

  def index
    authorize GoodsReceipt
    @filters = filter_params

    @goods_receipts = policy_scope(GoodsReceipt)
                       .for_warehouse(@filters[:warehouse_id])
                       .for_supplier(@filters[:supplier_id])
                       .for_approval_status(@filters[:approval_status])
                       .for_receiving_status(@filters[:receiving_status])
                       .on_or_after(parsed_date(@filters[:date_from]))
                       .on_or_before(parsed_date(@filters[:date_to]))
                       .recent
                       .includes(:supplier, :warehouse)

    @filter_warehouses = accessible_warehouses(Inventory::WarehousePermissions::RECEIPTS_VISIBLE)
    @filter_suppliers  = current_user.business.suppliers.ordered
    @active_filters    = @filters.values.any?(&:present?)
    @filtered_count    = @goods_receipts.count
  end

  def show
    @goods_receipt = find_receipt(:show,
      includes: [ :funding_source, :custody_transactions, :created_by, :decided_by, :confirmed_by, :voided_by,
                 { purchase_request: [ :supplier, { items: :supplier } ] } ]
    )
    authorize @goods_receipt
    @items           = @goods_receipt.items.includes(product: Product::IMAGE_PRELOAD)
    @settlements     = @goods_receipt.financial_settlements.chronological
                                     .includes(:created_by, :custody_transaction, :funding_source,
                                               { reversal: :created_by }, :reverses_settlement).to_a
    # funding_source is polymorphic (CustodyAccount or PurchaseRequestAdvance);
    # only custody accounts have a holder to preload.
    ActiveRecord::Associations::Preloader.new(records: @settlements.map(&:funding_source).grep(CustodyAccount),
                                              associations: :user).call
    @advance_allocator = Inventory::PurchaseRequestAdvanceAllocator.new(@goods_receipt) if @goods_receipt.purchase_request
    @custody_payment_preview = custody_payment_preview
    @settlement_total = @goods_receipt.settlement_total
    @settled_amount   = @settlements.sum(&:amount)
    @remaining_amount = [ @settlement_total - @settled_amount, 0 ].max
    @audit_logs      = AuditLog.for_auditable(@goods_receipt).recent.includes(:actor)
    @timeline_events = build_timeline_events
  end

  def new
    # Default to Employee Custody only for a user who can actually use it;
    # otherwise no kind is pre-selected and the user must choose one.
    @goods_receipt = current_user.business.goods_receipts.build(
      received_on: Date.current, funding_source_kind: (own_custody_account ? "employee_custody" : nil)
    )

    if params[:purchase_request_id].present?
      @purchase_request = find_receivable_purchase_request(params[:purchase_request_id])
      # Only the request's responsible employee may pay from custody (none
      # when the request has no responsible employee).
      @goods_receipt.funding_source_kind = nil if @purchase_request.responsible_employee_id != current_user.id
      @receipt_supplier_options = receipt_supplier_options(@purchase_request)

      # Several supplier groups (suppliers, or the lines without one) still have
      # outstanding lines: the user first picks which this receipt is for.
      if receipt_supplier_choice_needed?
        authorize @goods_receipt
        render :choose_supplier and return
      end

      prefill_from_purchase_request(@purchase_request)

      if @goods_receipt.items.empty?
        redirect_to inventory_purchase_request_path(@purchase_request),
                    alert: t("inventory.purchase_requests.errors.nothing_remaining") and return
      end
    else
      @goods_receipt.items.build
    end

    authorize @goods_receipt
    load_options
  end

  def create
    @goods_receipt = current_user.business.goods_receipts.build(receipt_params)
    @goods_receipt.created_by = current_user
    authorize @goods_receipt
    ensure_warehouses_accessible!(@goods_receipt.warehouse_id, permissions: Inventory::WarehousePermissions::RECEIPTS[:create])

    # The linked request must be one the user may receive against — the New
    # Receipt form's own rule (INV-GR-1); the model validations
    # (purchase_request_supplier_matches, line groups) stay the hard data guard.
    if @goods_receipt.purchase_request_id.present?
      @purchase_request = authorize_receivable_request!(@goods_receipt.purchase_request_id)
      @receipt_supplier_options = receipt_supplier_options(@purchase_request)
    end

    result = Inventory::GoodsReceiptDraftService.new(@goods_receipt, actor: current_user).call
    if result.ok?
      redirect_to inventory_goods_receipt_path(@goods_receipt), notice: t("inventory.goods_receipts.created")
    else
      load_options
      @goods_receipt.items.build if @goods_receipt.items.empty?
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    @goods_receipt = find_receipt(:create)
    authorize @goods_receipt
    load_options
  end

  def update
    @goods_receipt = find_receipt(:create)
    authorize @goods_receipt
    @goods_receipt.assign_attributes(receipt_params)
    ensure_warehouses_accessible!(@goods_receipt.warehouse_id, permissions: Inventory::WarehousePermissions::RECEIPTS[:create])
    # Linking (or moving) a draft to a request: the same rule as on create (INV-GR-1).
    if @goods_receipt.purchase_request_id.present? && @goods_receipt.will_save_change_to_purchase_request_id?
      authorize_receivable_request!(@goods_receipt.purchase_request_id)
    end

    result = Inventory::GoodsReceiptDraftService.new(@goods_receipt, actor: current_user).call
    if result.ok?
      redirect_to inventory_goods_receipt_path(@goods_receipt), notice: t("inventory.goods_receipts.updated")
    else
      load_options
      render :edit, status: :unprocessable_entity
    end
  end

  def submit
    @goods_receipt = find_receipt(:create)
    authorize @goods_receipt, :submit_for_approval?
    result = Inventory::GoodsReceiptApproval.new(goods_receipt_id: @goods_receipt.id, actor: current_user).submit!
    redirect_with_result(result, ok_message: t("inventory.goods_receipts.submitted"))
  end

  def approve
    @goods_receipt = find_receipt(:approve)
    authorize @goods_receipt, :approve?
    result = Inventory::GoodsReceiptApproval.new(goods_receipt_id: @goods_receipt.id, actor: current_user).approve!
    redirect_with_result(result, ok_message: t("inventory.goods_receipts.approved"))
  end

  def reject
    @goods_receipt = find_receipt(:approve)
    authorize @goods_receipt, :reject?
    result = Inventory::GoodsReceiptApproval.new(goods_receipt_id: @goods_receipt.id, actor: current_user)
                                            .reject!(reason: params[:rejection_reason])
    redirect_with_result(result, ok_message: t("inventory.goods_receipts.rejected"))
  end

  def confirm
    @goods_receipt = find_receipt(:confirm)
    authorize @goods_receipt, :confirm?
    result = Inventory::GoodsReceiptConfirmationService.new(goods_receipt_id: @goods_receipt.id, actor: current_user).call
    redirect_with_result(result, ok_message: t("inventory.goods_receipts.confirmed"))
  end

  def void
    @goods_receipt = find_receipt(:void)
    authorize @goods_receipt, :void?
    result = Inventory::GoodsReceiptVoider.new(goods_receipt_id: @goods_receipt.id, actor: current_user, reason: params[:void_reason]).call
    if result.ok?
      redirect_to inventory_goods_receipt_path(@goods_receipt), notice: t("inventory.goods_receipts.voided")
    else
      redirect_to inventory_goods_receipt_path(@goods_receipt),
                  alert: result.error.presence || @goods_receipt.errors.full_messages.to_sentence.presence || t("inventory.void.failed")
    end
  end

  # Requester self-service cancel of a not-yet-approved receipt — nothing has
  # been posted yet, so this reuses the exact same void machinery as #void
  # (Inventory::GoodsReceiptVoider), just gated by :cancel? instead of :void?
  # and labeled "Cancel Request" in the UI. See GoodsReceiptPolicy#cancel?.
  def cancel
    @goods_receipt = find_receipt(:create)
    authorize @goods_receipt, :cancel?
    result = Inventory::GoodsReceiptVoider.new(goods_receipt_id: @goods_receipt.id, actor: current_user, reason: params[:cancellation_reason],
                                               permissions: Inventory::WarehousePermissions::RECEIPTS[:create]).call
    if result.ok?
      redirect_to inventory_goods_receipt_path(@goods_receipt), notice: t("inventory.goods_receipts.cancelled")
    else
      redirect_to inventory_goods_receipt_path(@goods_receipt),
                  alert: result.error.presence || @goods_receipt.errors.full_messages.to_sentence.presence || t("inventory.void.failed")
    end
  end

  private

  # 2026-11-29: this screen's own View permission admits it; each action
  # still authorizes.
  def admitted_without_inventory_view? = policy(GoodsReceipt).index?

  def filter_params
    params.permit(:warehouse_id, :supplier_id, :approval_status, :receiving_status, :date_from, :date_to)
  end

  def parsed_date(value)
    return nil if value.blank?

    Date.parse(value.to_s)
  rescue ArgumentError
    nil
  end

  # P2: looked up through the view permissions OR `operation`'s own
  # (Inventory::WarehousePermissions.lookup) — each action names its own.
  def find_receipt(operation, includes: [])
    find_inventory_document(GoodsReceipt, :goods_receipt, operation, includes: includes)
  end

  # Back to where the action was taken — the Show page, or the index row (with
  # its filters) — falling back to the receipt's Show page.
  def redirect_with_result(result, ok_message:)
    flash = result.ok? ? { notice: ok_message } : { alert: result.error }
    redirect_back fallback_location: inventory_goods_receipt_path(@goods_receipt), **flash
  end

  def load_options
    @warehouses      = accessible_warehouses(Inventory::WarehousePermissions::RECEIPTS[:create])
    @suppliers       = current_user.business.suppliers.ordered
    # Line pickers search the catalogue on demand; only each line's own product
    # is rendered (request-line rows too — possibly no longer transactable).
    lines = @goods_receipt.items.to_a
    preload_line_products(lines)
    # Each request line's ordered / received / remaining figures.
    request_lines = lines.select(&:purchase_request_item_id).reject { |line| line.association(:purchase_request_item).loaded? }
    if request_lines.any?
      ActiveRecord::Associations::Preloader.new(
        records: request_lines, associations: { purchase_request_item: { goods_receipt_items: :goods_receipt } }
      ).call
    end
    @product_barcodes = Product.barcode_lookup(lines.map(&:product_id))
    @custody_account = own_custody_account
    @custody_balance = @custody_account&.computed_balance
  end

  # Display only — the account a receipt is actually charged to is resolved
  # (with the same rule) by Inventory::GoodsReceiptDraftService.
  def own_custody_account
    @own_custody_account ||= current_user.custody_accounts.active.find_by(business_id: current_user.business_id)
  end

  def receipt_params
    params.require(:goods_receipt).permit(
      :warehouse_id, :supplier_id, :received_on, :notes, :funding_source_kind, :purchase_request_id, invoices: [],
      items_attributes: [ :id, :product_id, :quantity, :unit_cost, :purchase_request_item_id, :_destroy ]
    )
  end

  # Loads the Purchase Request a new receipt is being created from, enforcing
  # both authorization (create_goods_receipts, same as any other receipt) and
  # the business rule that it must still have something outstanding
  # (PurchaseRequestPolicy#create_goods_receipt?).
  # A request id submitted with a receipt: found through the receive lookup and
  # authorized like the New Receipt form (PurchaseRequestPolicy#create_goods_receipt?).
  def authorize_receivable_request!(id)
    purchase_request = PurchaseRequestPolicy.receivable_request(current_user, id, includes: RECEIVING_INCLUDES)
    raise Pundit::NotAuthorizedError unless purchase_request

    authorize purchase_request, :create_goods_receipt?
    purchase_request
  end

  def find_receivable_purchase_request(id)
    purchase_request = find_inventory_document(PurchaseRequest, :purchase_request, :receive, id: id, includes: RECEIVING_INCLUDES)
    authorize purchase_request, :create_goods_receipt?
    purchase_request
  end

  # Inherits supplier, products, unit prices, and remaining quantities from
  # the Purchase Request — the user never re-enters them. The warehouse is the
  # request's own (or, for a legacy request, the one warehouse all its lines
  # named — see PurchaseRequest#receiving_warehouse_id); otherwise it is left
  # blank and the form requires an explicit choice — never a guess.
  #
  # Supplier: a legacy request's one supplier. Otherwise the chosen supplier
  # group (see #receipt_supplier_id) and ONLY its outstanding lines —
  # PurchaseRequest#outstanding_items_for_supplier; GoodsReceipt and
  # GoodsReceiptItem enforce the same groups on save.
  # Before approval of a custody-funded receipt: what the custody account will
  # look like after paying the amount due (advances already deducted). Display
  # only — a negative result is allowed and never blocks approval.
  def custody_payment_preview
    Inventory::CustodyPaymentPreview.for(@goods_receipt, allocator: @advance_allocator)
  end

  def prefill_from_purchase_request(purchase_request)
    supplier_id = receipt_supplier_id(purchase_request)
    @goods_receipt.purchase_request = purchase_request
    @goods_receipt.supplier_id      = supplier_id
    @goods_receipt.warehouse_id     = purchase_request.receiving_warehouse_id

    purchase_request.outstanding_items_for_supplier(supplier_id).each do |item|
      @goods_receipt.items.build(product_id: item.product_id, quantity: item.remaining_quantity,
                                 unit_cost: item.unit_price, purchase_request_item: item)
    end
  end

  # The request's supplier groups with outstanding lines
  # (PurchaseRequest#receiving_supplier_groups) as [label, supplier_id param]
  # pairs — "none" for the lines without a supplier. Empty for a legacy request.
  def receipt_supplier_options(purchase_request)
    purchase_request.receiving_supplier_groups.map do |supplier|
      supplier ? [ supplier.name, supplier.id.to_s ] : [ t("inventory.goods_receipts.no_supplier_lines"), RECEIPT_NO_SUPPLIER ]
    end
  end

  def chosen_receipt_supplier
    value = params[:supplier_id].to_s
    value if value.present? && @receipt_supplier_options.any? { |_, option| option == value }
  end

  def receipt_supplier_choice_needed?
    chosen_receipt_supplier.nil? && @receipt_supplier_options.size > 1
  end

  # The chosen group, or the only one: a supplier id, or nil for the lines
  # without a supplier (the user then records the actual supplier on the
  # receipt). A legacy request: its one supplier.
  def receipt_supplier_id(purchase_request)
    return purchase_request.supplier_id if purchase_request.legacy_supplier?

    chosen = chosen_receipt_supplier || @receipt_supplier_options.first&.last
    chosen.nil? || chosen == RECEIPT_NO_SUPPLIER ? nil : chosen.to_i
  end

  # Builds the show page's Activity Timeline: one entry per event that
  # actually happened, in chronological order. Only :created (created_at is a
  # guaranteed column) and :settled (sourced from @settlements, never from an
  # audit log — settlement creation isn't separately audited) skip the audit
  # log; every decision/lifecycle step is sourced from @audit_logs rather than
  # the receipt's own decided_at/decided_by columns, since those are
  # overwritten on each decision and would lose history across a
  # reject → resubmit → approve cycle. No queries here — everything is
  # already preloaded on @goods_receipt / @audit_logs / @settlements by #show.
  def build_timeline_events
    events = [ { type: :created, time: @goods_receipt.created_at, actor: @goods_receipt.created_by } ]

    @audit_logs.each do |log|
      case log.action
      when "submit_for_approval"
        events << { type: :submitted, time: log.created_at, actor: log.actor }
      when "approve"
        events << { type: :approved, time: log.created_at, actor: log.actor }
      when "reject"
        events << { type: :rejected, time: log.created_at, actor: log.actor, data: log.metadata["reason"] }
      when "confirm"
        events << { type: :received, time: log.created_at, actor: log.actor }
      when "void"
        events << { type: :voided, time: log.created_at, actor: log.actor, data: log.metadata["reason"] }
      when "reverse_settlement"
        events << { type: :settlement_reversed, time: log.created_at, actor: log.actor, data: log.metadata["reason"] }
      end
    end

    # Only original payments, never their reversals — a single reversal gets
    # its own :settlement_reversed entry (from the audit log, which carries the
    # reason), a void its :voided entry; per-row detail lives in the
    # Settlement History ledger.
    # Placed by when the payment was RECORDED (created_at), not its payment
    # date (settled_at, often a bare date → midnight), so the timeline stays
    # in true chronological order; the ledger row shows the payment date.
    @settlements.reject(&:reversal?).each do |settlement|
      events << { type: :settled, time: settlement.created_at, actor: settlement.created_by, data: settlement }
    end

    events.sort_by { |event| event[:time] }
  end
end
