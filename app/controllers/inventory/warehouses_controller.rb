class Inventory::WarehousesController < Inventory::BaseController
  def index
    authorize Warehouse
    base = policy_scope(Warehouse, policy_scope_class: WarehousePolicy::CatalogScope) # business + reachable warehouses — the filter only narrows it
    by_kind = base.group(:kind).count
    @kind_counts = {
      "all"          => by_kind.values.sum,
      "central"      => by_kind["central"].to_i,
      "branch"       => by_kind["branch"].to_i,
      "unclassified" => by_kind[nil].to_i
    }
    @kind_filter = Warehouse::KIND_FILTERS.include?(params[:kind]) ? params[:kind] : nil
    # The Location column: the ASSOCIATED location (associated_branch_id) once
    # the D1 switch is on, the legacy owner (branch_id) until then — preloaded
    # either way (helpers/inventory_helper.rb#warehouse_location_label).
    location = Inventory::LocationAssociationReads.enabled? ? :associated_branch : :branch
    @warehouses  = base.for_kind_filter(@kind_filter).includes(location).ordered
  end

  def show
    @warehouse = find_warehouse
    authorize @warehouse
  end

  def new
    @warehouse = current_user.business.warehouses.build(status: "active")
    authorize @warehouse
  end

  # A manually created warehouse is always central: the kind is fixed here and
  # never read from the request (warehouse_params has no kind or branch_id).
  # Branch warehouses come only from branch provisioning.
  def create
    authorize Warehouse, :create?
    result = Inventory::WarehouseManager.new(actor: current_user).create(
      kind: "central",
      name: warehouse_params[:name],
      description: warehouse_params[:description],
      status: warehouse_params[:status].presence || "active"
    )
    if result.ok?
      redirect_to inventory_warehouse_path(result.warehouse), notice: t("inventory.warehouses.created")
    else
      @warehouse = result.warehouse ||
                   current_user.business.warehouses.build(warehouse_params.slice(:name, :description))
      @warehouse.errors.add(:base, result.error) if @warehouse.errors.empty?
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    @warehouse = find_warehouse
    authorize @warehouse
  end

  # Through Inventory::WarehouseManager (2026-11-29), which re-checks the
  # policy under a row lock and audits the change — no longer a direct write.
  def update
    @warehouse = find_warehouse
    authorize @warehouse
    result = manager.update(warehouse_id: @warehouse.id, **warehouse_params.to_h.symbolize_keys)
    if result.ok?
      redirect_to inventory_warehouse_path(result.warehouse), notice: t("inventory.warehouses.updated")
    else
      @warehouse = result.warehouse || @warehouse
      @warehouse.errors.add(:base, result.error) if @warehouse.errors.empty?
      render :edit, status: :unprocessable_entity
    end
  end

  # Deletion needs a reason and nothing referencing the warehouse; the
  # manager removes it from roles' Selected Warehouses lists and audits it
  # (the direct destroy raised on those lists' foreign key).
  def destroy
    @warehouse = find_warehouse
    authorize @warehouse
    result = manager.destroy(warehouse_id: @warehouse.id, reason: params[:reason])
    if result.ok?
      redirect_to inventory_warehouses_path, notice: t("inventory.warehouses.destroyed")
    else
      redirect_to inventory_warehouse_path(@warehouse), alert: result.error
    end
  end

  private

  # Catalogue access (2026-11-29): the resource's own View / Manage permission
  # admits this screen without the inventory gate; each action still authorizes.
  def admitted_without_inventory_view? = policy(Warehouse).index?

  def manager = Inventory::WarehouseManager.new(actor: current_user)

  def find_warehouse
    policy_scope(Warehouse, policy_scope_class: WarehousePolicy::CatalogScope).find(params[:id])
  end

  def warehouse_params
    params.require(:warehouse).permit(:name, :description, :status)
  end
end
