# Stock Transfer workflow screens. Orchestration only: every state change goes
# through its Inventory::StockTransfer* service (which re-applies the
# permission, warehouse reach, locks and audit itself) — the controller passes
# the transfer's id, never a loaded record.
class Inventory::StockTransfersController < Inventory::BaseController
  PER_PAGE = 25

  def index
    authorize StockTransfer
    scope    = policy_scope(StockTransfer)
    @history = Inventory::StockTransferHistory.new(scope, params.permit(*Inventory::StockTransferHistory::FILTERS))
    @status_counts = scope.active.group(:status).count
    # Summary cards: the viewer's whole (policy-scoped) list, before filters —
    # stored statuses only, from the counts above plus one COUNT.
    @summary = { "total" => scope.count }
               .merge(%w[pending_approval awaiting_dispatch in_transit discrepancy received].index_with { |s| @status_counts.fetch(s, 0) })
    filtered = @history.relation.recent
    @total_filtered = filtered.count
    @total_pages    = [ (@total_filtered.to_f / PER_PAGE).ceil, 1 ].max
    @page           = params[:page].to_i.clamp(1, @total_pages)
    @stock_transfers = filtered.limit(PER_PAGE).offset((@page - 1) * PER_PAGE)
                               .includes({ source_warehouse: :branch }, { destination_warehouse: :branch },
                                         :created_by, :approved_by, :dispatched_by, :items, :receipts)
    @filter_warehouses = accessible_warehouses(Inventory::WarehousePermissions.transfers_visible)
    @filter_people     = current_user.business.users.where(id: people_ids(scope)).order(:first_name, :last_name)
    pending_stock_transfer_approvals_count # shared with the workspace badge: one count per request
  end

  def show
    @stock_transfer = find_transfer(:show)
    authorize @stock_transfer
    @items = @stock_transfer.items.includes(product: [ :product_barcodes, Product::IMAGE_PRELOAD ]).sort_by(&:id)
    @receipts    = @stock_transfer.receipts.includes(:received_by, lines: { stock_transfer_item: :product }).order(:received_at, :id).to_a
    @resolutions = @stock_transfer.resolutions.includes(:resolved_by, stock_transfer_item: :product).order(:resolved_at, :id).to_a
    @audit_logs  = AuditLog.for_auditable(@stock_transfer).includes(:actor).order(:created_at, :id).to_a
    @timeline    = Inventory::StockTransferTimeline.new(@stock_transfer, audit_logs: @audit_logs,
                                                        receipts: @receipts, resolutions: @resolutions).events
    @products_by_id = @items.to_h { |item| [ item.product_id, item.product ] }
    # Lines of the original request (the durable submission snapshot) an
    # approver removed — shown as removed on the review screen.
    submitted = @audit_logs.reverse.find { |log| log.action == "submit_for_approval" }
    requested = Array(submitted&.metadata&.dig("requested_lines")).index_by { |line| line["product_id"].to_i }
    removed_ids = requested.keys - @items.map(&:product_id)
    @removed_lines = Product.where(id: removed_ids).map { |product| [ product, requested[product.id]["quantity"] ] }
    @progress = Inventory::StockTransferProgress.for(@stock_transfer, items: @items) if @stock_transfer.via_transit? && @stock_transfer.dispatched?
    if @stock_transfer.editable? || @stock_transfer.awaiting_dispatch?
      @availability_lines = Inventory::StockAvailability.transfer_lines_for(@stock_transfer).index_by { |line| line.product.id }
    end
  end

  def new
    @stock_transfer = current_user.business.stock_transfers.build(
      transferred_on: BusinessDay.current(context: current_user.business)
    )
    @stock_transfer.items.build
    authorize @stock_transfer
    load_options
    # One destination the user may transfer into: it is the only choice — preselected.
    @stock_transfer.destination_warehouse_id = @destination_warehouses.first.id if @destination_warehouses.size == 1
  end

  def create
    authorize StockTransfer, :create?
    # Controller-level guard (the service re-checks): destination in the create scope, source of the business.
    ensure_create_ends!(transfer_params[:source_warehouse_id], transfer_params[:destination_warehouse_id])
    result = Inventory::StockTransferDraftService.new(actor: current_user, attributes: transfer_params).call
    if result.ok?
      if params[:submit_after_save].present? && policy(result.transfer).submit?
        submitted = Inventory::StockTransferSubmission.new(stock_transfer_id: result.transfer.id, actor: current_user).call
        return redirect_to inventory_stock_transfer_path(result.transfer),
                           (submitted.ok? ? { notice: t("inventory.stock_transfers.submitted") } : { alert: submitted.error })
      end
      redirect_to inventory_stock_transfer_path(result.transfer), notice: t("inventory.stock_transfers.draft_saved")
    else
      @stock_transfer = result.transfer
      surface_error(result)
      load_options
      @stock_transfer.items.build if @stock_transfer.items.empty?
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    @stock_transfer = find_transfer(:create, :edit_pending)
    authorize @stock_transfer, editing_permission(@stock_transfer)
    load_options
  end

  def update
    @stock_transfer = find_transfer(:create, :edit_pending)
    authorize @stock_transfer, editing_permission(@stock_transfer)
    result =
      if @stock_transfer.pending_approval?
        Inventory::StockTransferEditor.new(stock_transfer_id: @stock_transfer.id, actor: current_user,
                                           attributes: pending_params, lock_token: params[:lock_token]).call
      else
        ends = [ transfer_params[:source_warehouse_id] || @stock_transfer.source_warehouse_id,
                 transfer_params[:destination_warehouse_id] || @stock_transfer.destination_warehouse_id ]
        ensure_create_ends!(*ends)
        Inventory::StockTransferDraftService.new(stock_transfer_id: @stock_transfer.id, actor: current_user,
                                                 attributes: transfer_params, lock_token: params[:lock_token]).call
      end

    if result.ok?
      if params[:submit_after_save].present? && result.transfer.draft? && policy(result.transfer).submit?
        submitted = Inventory::StockTransferSubmission.new(stock_transfer_id: result.transfer.id, actor: current_user).call
        return redirect_to inventory_stock_transfer_path(result.transfer),
                           (submitted.ok? ? { notice: t("inventory.stock_transfers.submitted") } : { alert: submitted.error })
      end
      redirect_to inventory_stock_transfer_path(result.transfer), notice: t("inventory.stock_transfers.updated")
    else
      @stock_transfer = result.transfer
      surface_error(result)
      load_options
      render :edit, status: :unprocessable_entity
    end
  end

  def submit
    transition(:submit?, t("inventory.stock_transfers.submitted")) do |transfer|
      Inventory::StockTransferSubmission.new(stock_transfer_id: transfer.id, actor: current_user).call
    end
  end

  def approve
    transition(:approve?, nil) do |transfer|
      Inventory::StockTransferApproval.new(stock_transfer_id: transfer.id, actor: current_user).call
    end
  end

  def reject
    transition(:reject?, t("inventory.stock_transfers.rejected")) do |transfer|
      Inventory::StockTransferRejection.new(stock_transfer_id: transfer.id, actor: current_user,
                                            reason: params[:rejection_reason]).call
    end
  end

  def cancel
    transition(:cancel?, t("inventory.stock_transfers.cancelled")) do |transfer|
      Inventory::StockTransferCancellation.new(stock_transfer_id: transfer.id, actor: current_user,
                                               reason: params[:cancellation_reason]).call
    end
  end

  def dispatch_goods
    transition(:dispatch?, t("inventory.stock_transfers.dispatched")) do |transfer|
      Inventory::StockTransferDispatch.new(stock_transfer_id: transfer.id, actor: current_user).call
    end
  end

  def receive
    transition(:receive?, nil) do |transfer|
      Inventory::StockTransferReceiving.new(stock_transfer_id: transfer.id, actor: current_user,
                                            quantities: line_params(:receive, transfer).to_h,
                                            notes: params[:receipt_notes], close_shortfall: params[:close_shortfall]).call
    end
  end

  def resolve
    transition(:resolve?, nil) do |transfer|
      Inventory::StockTransferDiscrepancyResolution.new(stock_transfer_id: transfer.id, actor: current_user,
                                                        entries: line_params(:resolve, transfer, nested: StockTransferResolution::KINDS).to_h,
                                                        reason: params[:resolution_reason]).call
    end
  end

  def void
    @stock_transfer = find_transfer(:void)
    authorize @stock_transfer, :void?
    result = Inventory::DocumentVoider.new(@stock_transfer, user: current_user, reason: params[:void_reason]).call
    if result.ok?
      redirect_to inventory_stock_transfer_path(@stock_transfer), notice: t("inventory.stock_transfers.voided")
    else
      redirect_to inventory_stock_transfer_path(@stock_transfer),
                  alert: @stock_transfer.errors.full_messages.to_sentence.presence || t("inventory.void.failed")
    end
  end

  # Live figures for the transfer form / a pending transfer: per product,
  # source on hand / reserved (by OTHER documents) / available, destination
  # on hand and incoming. Read-only. Both ends: warehouses of the business
  # (never another business's, never the transit warehouse); the destination
  # (when given) reachable. The source's figures are returned in full when
  #   * the user is CREATING a transfer (owner approval 2026-11-29): any source
  #     of the business, for a destination the create scope reaches
  #     (StockTransferWorkflow.create_reaches?) — whatever their warehouse scope;
  #   * or ONE of the screens' permissions reaches both ends (the pending-edit
  #     and approval screens — unchanged).
  # Otherwise they are withheld (source_hidden).
  def availability
    authorize StockTransfer, :availability?
    source_id      = params.require(:source_warehouse_id)
    destination_id = params[:destination_warehouse_id].presence
    [ source_id, destination_id ].compact.each do |id|
      raise Pundit::NotAuthorizedError unless Inventory::StockTransferWorkflow.business_warehouse?(current_user, id)
    end
    ensure_warehouses_accessible!(destination_id, permissions: availability_permissions) if destination_id
    source_visible = creating_from?(source_id, destination_id) ||
                     Inventory::WarehouseReach.permits_together?(current_user, *[ source_id, destination_id ].compact,
                                                                 permissions: availability_permissions)
    product_ids = current_user.business.products.where(id: Array(params[:product_ids])).pluck(:id)
    excluding   = (find_transfer(:create, :edit_pending, :approve, id: params[:stock_transfer_id]).id if params[:stock_transfer_id].present?)
    rows = availability_rows(source_id.to_i, destination_id&.to_i, product_ids, excluding)
    rows.each { |row| row.merge!(source_on_hand: nil, source_reserved: nil, source_available: nil) } unless source_visible
    render json: { products: rows, source_hidden: !source_visible }
  end

  # "Get Low-Stock Products": the destination's replenishment suggestions,
  # capped by the source's available stock (Inventory::TransferReplenishment).
  # Rendered as the modal's body; nothing is created.
  # Create-only (I5): exactly the rule of creating the transfer
  # (StockTransferWorkflow.create_reaches?, 2026-11-29) — the destination
  # inside the CREATE permission's scope, the source any warehouse of the
  # business (never another business's, never transit) — so an approve or
  # edit-pending scope never widens it.
  def replenishment
    authorize StockTransfer, :create?
    source_id      = params.require(:source_warehouse_id)
    destination_id = params[:destination_warehouse_id].presence
    raise ActionController::ParameterMissing, :destination_warehouse_id if destination_id.nil?
    raise Pundit::NotAuthorizedError unless Inventory::StockTransferWorkflow.create_reaches?(current_user, source_id, destination_id)

    source_id, destination_id = source_id.to_i, destination_id.to_i

    @suggestions = Inventory::TransferReplenishment.new(business: current_user.business, source_warehouse_id: source_id,
                                                         destination_warehouse_id: destination_id).suggestions
    preload_product_images(@suggestions.map(&:product))
    render partial: "replenishment", locals: { suggestions: @suggestions }
  end

  private

  # P2: looked up through the view permissions OR the operations' own (either
  # end inside their scope — Inventory::WarehousePermissions.lookup); the
  # operation's policy then checks the end(s) it needs.
  def find_transfer(*operations, id: params[:id])
    find_inventory_document(StockTransfer, :stock_transfer, *operations, id: id)
  end

  # Creating / editing a draft (owner decision 2026-11-29): the destination
  # inside the create scope, the source any operational warehouse of the
  # business — never another business's or the transit warehouse, whatever
  # the form sends (StockTransferWorkflow.create_reaches?, which the services
  # re-apply). Missing ends: the model's presence validation answers. Like
  # ensure_warehouses_accessible!, it does not apply to the owner (nil reach):
  # their requests reach the services, which refuse on their own (422).
  def ensure_create_ends!(source_id, destination_id)
    return if source_id.blank? && destination_id.blank?
    return if accessible_warehouse_ids(Inventory::WarehousePermissions.transfer(:create)).nil?

    raise Pundit::NotAuthorizedError unless Inventory::StockTransferWorkflow.create_reaches?(current_user, source_id.presence, destination_id.presence)
  end

  # Each workflow step's lookup: the operation its policy method checks.
  TRANSITION_OPERATIONS = { submit?: :create, approve?: :approve, reject?: :reject, cancel?: :cancel,
                            dispatch?: :dispatch, receive?: :receive, resolve?: :resolve }.freeze

  # Operation-permission screens: any transfer permission admits the user
  # without the inventory view; each action still authorizes itself.
  def admitted_without_inventory_view? = Inventory::StockTransferAuthorization.any?(current_user)

  def editing_permission(transfer) = transfer.pending_approval? ? :edit_pending? : :update?

  # The availability lookup — and ONLY it — serves the create, edit-pending
  # and approve screens (StockTransferPolicy#availability?), so it reads the
  # warehouses of any of those three permissions: read-only figures for a
  # screen the user may open. Replenishment does not use this list (I5).
  def availability_permissions = (Inventory::WarehousePermissions.transfer(:create) + Inventory::WarehousePermissions.transfer(:edit_pending) + Inventory::WarehousePermissions.transfer(:approve)).uniq

  # The availability lookup made while creating a transfer (owner approval
  # 2026-11-29): the user may create, and the ends pass the create rule — any
  # source of the business, a destination (when chosen) in the create scope.
  def creating_from?(source_id, destination_id)
    Inventory::StockTransferAuthorization.permits?(current_user, :create) &&
      Inventory::StockTransferWorkflow.create_reaches?(current_user, source_id, destination_id)
  end

  def transition(permission, notice)
    @stock_transfer = find_transfer(TRANSITION_OPERATIONS.fetch(permission))
    authorize @stock_transfer, permission
    result = yield(@stock_transfer)
    if result.ok?
      redirect_to inventory_stock_transfer_path(@stock_transfer), notice: notice || outcome_notice(result.transfer)
    else
      redirect_to inventory_stock_transfer_path(@stock_transfer), alert: result.error
    end
  end

  # The notice of a step whose outcome depends on the transfer's new status.
  def outcome_notice(transfer)
    t("inventory.stock_transfers.outcomes.#{transfer.status}", default: t("inventory.stock_transfers.updated"))
  end

  # Per-line quantities keyed by the transfer's OWN line ids only (any other
  # key is dropped); nested: the allowed sub-keys of each line.
  def line_params(key, transfer, nested: nil)
    ids = transfer.items.ids.map(&:to_s)
    allowed = nested ? ids.map { |id| { id => nested } } : ids
    params.fetch(key, ActionController::Parameters.new).permit(*allowed)
  end

  def surface_error(result)
    return if result.error.blank? || @stock_transfer.errors.full_messages.include?(result.error)

    @stock_transfer.errors.add(:base, result.error)
  end

  def availability_rows(source_id, destination_id, product_ids, excluding_transfer_id)
    return [] if product_ids.empty?

    on_hand  = Inventory::StockAvailability.on_hand_by(warehouse_ids: [ source_id, destination_id ].compact, product_ids: product_ids)
    reserved = Inventory::StockAvailability.reserved_by(warehouse_ids: source_id, product_ids: product_ids,
                                                        excluding_transfer_id: excluding_transfer_id)
    incoming = if destination_id
                 Inventory::TransferIncoming.by_product(business_id: current_user.business_id, warehouse_id: destination_id,
                                                        product_ids: product_ids)
    else
                 {}
    end
    product_ids.map do |id|
      source_on_hand = on_hand[[ source_id, id ]].to_d
      held           = reserved[[ source_id, id ]].to_d
      { product_id: id,
        source_on_hand: source_on_hand.to_s("F"), source_reserved: held.to_s("F"),
        source_available: [ source_on_hand - held, 0 ].max.to_s("F"),
        destination_on_hand: (on_hand[[ destination_id, id ]].to_d.to_s("F") if destination_id),
        destination_incoming: (incoming[id].to_d.to_s("F") if destination_id) }
    end
  end

  # Everyone who requested, approved, dispatched or received one of the
  # visible transfers — the "person" filter's choices.
  def people_ids(scope)
    ids = scope.pluck(:created_by_id, :approved_by_id, :dispatched_by_id).flatten
    ids += StockTransferReceipt.where(stock_transfer_id: scope.select(:id)).distinct.pluck(:received_by_id)
    ids.compact.uniq
  end

  # Source: every active operational warehouse of the business, with its full
  # stock figures (2026-11-29; the server still decides — ensure_create_ends!).
  # Destination: only the warehouses the create scope reaches.
  def load_options
    @source_warehouses      = current_user.business.warehouses.operational.active.ordered.includes(:branch)
    @destination_warehouses = accessible_warehouses(Inventory::WarehousePermissions.transfer(:create)).includes(:branch).to_a
    # Line pickers search the catalogue on demand; only each line's product is rendered.
    preload_line_products(@stock_transfer&.items)
  end

  # The request date is not a user input: a draft carries the current
  # Business Day; dispatch (or a direct transfer's approval) sets the posting day.
  def transfer_params
    params.require(:stock_transfer).permit(
      :source_warehouse_id, :destination_warehouse_id, :notes,
      items_attributes: [ :id, :product_id, :quantity, :_destroy ]
    )
  end

  # An approver edits lines and notes only; the warehouses are fixed.
  def pending_params
    params.require(:stock_transfer).permit(
      :source_warehouse_id, :destination_warehouse_id, :notes,
      items_attributes: [ :id, :product_id, :quantity, :_destroy ]
    )
  end
end
