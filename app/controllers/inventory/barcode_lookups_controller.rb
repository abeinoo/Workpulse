# Shared JSON lookup used by the barcode-scanner Stimulus controller on every
# inventory document form (goods receipt, stock issue, stock transfer, and later
# stock count / purchase orders / adjustments). Scoped through ProductPolicy so a
# warehouse-restricted user can only resolve products they may already see.
#
# With warehouse_id (the Products index's warehouse context — a warehouse the
# viewer reaches), a product excluded from that warehouse is never returned
# (Product.not_excluded_from): the answer is 404 "not_available_in_warehouse",
# so the scanner can say so instead of "not found".
class Inventory::BarcodeLookupsController < Inventory::BaseController
  def show
    authorize Product, :pick?

    warehouse = requested_product_list_warehouse
    return render(json: { error: "forbidden" }, status: :forbidden) if warehouse == :unreachable

    scope  = policy_scope(Product).active
    result = lookup(warehouse ? scope.not_excluded_from([ warehouse.id ]) : scope)
    if result
      product = result.product
      preload_product_images([ product ])
      render json: product_picker_json(product).merge(matched_on: result.matched_on)
    elsif warehouse && lookup(scope)
      render json: { error: "not_available_in_warehouse", warehouse: warehouse.name }, status: :not_found
    else
      render json: { error: "not_found" }, status: :not_found
    end
  end

  private

  def lookup(scope) = Inventory::BarcodeLookup.new(scope, business_id: current_user.business_id).find(params[:code])

  # The product pickers serve Stock Issue creation and Quick Issue too.
  def admitted_without_inventory_view? = policy(Product).pick?
end
