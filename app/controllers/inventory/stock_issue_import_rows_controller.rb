class Inventory::StockIssueImportRowsController < Inventory::BaseController
  def resolve
    @batch = find_batch
    result = Inventory::Imports::StockIssueImportRowResolver.new(
      current_user.business, params[:id], user: current_user,
      product_id: row_params[:product_id].presence,
      sku:        row_params[:sku].presence,
      quantity:   row_params[:quantity].presence
    ).call
    @row = result.row
    render_row_update
  end

  def skip
    @batch = find_batch
    result = Inventory::Imports::StockIssueImportRowResolver.new(
      current_user.business, params[:id], user: current_user, skip: true
    ).call
    @row = result.row
    render_row_update
  end

  private

  def admitted_without_inventory_view? = current_user.can?(:view_stock_issues)

  def render_row_update
    @batch.reload
    preload_product_images([ @row.product ]) # the re-rendered row's thumbnail
    respond_to do |format|
      format.turbo_stream
      format.html { redirect_to inventory_stock_issue_import_batch_path(@batch) }
    end
  end

  def row_params
    params.permit(:product_id, :sku, :quantity)
  end

  def find_batch
    authorize StockIssue, :create?
    batch = current_user.business.stock_issue_import_batches.find(params[:stock_issue_import_batch_id])
    ensure_warehouses_accessible!(batch.warehouse_id, permissions: Inventory::WarehousePermissions.issue(:create))
    batch
  end
end
