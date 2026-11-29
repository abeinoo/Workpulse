class Laundry::LaundryBatchConsumptionsController < Laundry::BaseController
  before_action :set_batch

  def create
    authorize @laundry_batch, :record_consumption?

    product = current_user.business.products.find(params[:product_id])
    # Only an operational warehouse of the user's business that they reach for
    # record_batch_consumption; anything else, another business's included, is
    # refused before any stock is touched (the service checks it again).
    reach = current_user.inventory_warehouse_ids(*Inventory::WarehousePermissions::LAUNDRY_CONSUMPTION)
    warehouses = current_user.business.warehouses.operational
    warehouses = warehouses.where(id: reach) if reach
    warehouse = warehouses.find_by(id: params[:warehouse_id])
    raise Pundit::NotAuthorizedError if warehouse.nil?

    result = Laundry::LaundryBatchService.new(@laundry_batch)
                                         .record_consumption(actor: current_user, warehouse: warehouse,
                                                             product: product, quantity: params[:quantity])

    if result.ok?
      redirect_to laundry_laundry_batch_path(@laundry_batch), notice: t("laundry.batches.consumption_recorded")
    else
      redirect_to laundry_laundry_batch_path(@laundry_batch), alert: result.error
    end
  end

  private

  def set_batch
    @laundry_batch = policy_scope(LaundryBatch).find(params[:laundry_batch_id])
  end
end
