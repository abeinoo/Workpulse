# JSON search behind the searchable product pickers (product-combobox): name,
# SKU or barcode, scoped by ProductPolicy (business isolation) and the
# picker's kind (Inventory::ProductPickerSearch). Read-only; at most 20 rows.
# With warehouse_id (a warehouse the viewer reaches), products excluded from
# that warehouse are never returned (Product.not_excluded_from).
class Inventory::ProductSearchesController < Inventory::BaseController
  def index
    authorize Product, :pick?
    kind = params[:kind].presence || "transactable"
    return head(:bad_request) unless Inventory::ProductPickerSearch.kind?(kind)

    warehouse = requested_product_list_warehouse
    return head(:forbidden) if warehouse == :unreachable

    scope    = policy_scope(Product).then { |s| warehouse ? s.not_excluded_from([ warehouse.id ]) : s }
    products = Inventory::ProductPickerSearch.new(scope, kind: kind).call(params[:q])
    render json: products.map { |product| product_picker_json(product) }
  end

  private

  # The product pickers serve Stock Issue creation and Quick Issue too.
  def admitted_without_inventory_view? = policy(Product).pick?
end
