class Laundry::LaundryBatchConsumptionsController < Laundry::BaseController
  before_action :set_batch

  def create
    authorize @laundry_batch, :record_consumption?

    product = current_user.business.products.find(params[:product_id])
    # The warehouse is never taken from the request (2026-12-02): consumption
    # comes only from the warehouse associated with the Laundry location, resolved — and
    # its reach for record_batch_consumption checked — by the service.
    result = Laundry::LaundryBatchService.new(@laundry_batch)
                                         .record_consumption(actor: current_user, product: product, quantity: params[:quantity])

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
