class Inventory::BaseController < ApplicationController
  before_action :authenticate_user!
  before_action :require_inventory_access!

  private

  def require_inventory_access!
    return if admitted_without_inventory_view?
    return if current_user.can?(:manage_inventory)   ||
              current_user.can?(:view_inventory_reports)

    redirect_to root_path, alert: t("flash.not_authorized")
  end

  # Screens that admit an operation permission on its own, without the
  # inventory view: the Stock Issue screens (view_stock_issues), the Quick
  # Issue popup (quick_issue_stock — it shows only the chosen product's
  # available quantity in the warehouses of the user's own issue branches) and
  # the product pickers (ProductPolicy#pick?). Every other inventory screen
  # keeps its gate, so these permissions never expose other stock levels or
  # inventory pages. Each such controller still
  # authorizes its own action.
  def admitted_without_inventory_view? = false

  # Pending transfers waiting for the current user's approval — the transfer
  # list's link and the dashboard's "Needs action" item. ONE count per request,
  # from the approvals queue's own relation (Inventory::PendingStockTransferApprovals);
  # pages that already loaded those rows set @pending_stock_transfer_approvals_count
  # first, so they cost no extra query. 0, with no query, without approve_stock_transfers.
  def pending_stock_transfer_approvals_count
    return @pending_stock_transfer_approvals_count if defined?(@pending_stock_transfer_approvals_count)

    @pending_stock_transfer_approvals_count =
      if Inventory::StockTransferAuthorization.permits?(current_user, :approve)
        Inventory::PendingStockTransferApprovals.for(current_user).count
      else
        0
      end
  end
  helper_method :pending_stock_transfer_approvals_count

  # Active warehouses the current user may use for `permissions` (an
  # Inventory::WarehousePermissions list — the form's or screen's own) — all
  # of them, or only the ones their warehouse rule / configured permission
  # scope allows. Used to populate every warehouse dropdown.
  def accessible_warehouses(permissions)
    relation = current_user.business.warehouses.operational.active.ordered
    ids = accessible_warehouse_ids(permissions)
    ids ? relation.where(id: ids) : relation
  end
  helper_method :accessible_warehouses

  # nil only for the business owner (every warehouse of their business);
  # otherwise the ids `permissions`' own warehouse scopes allow (possibly none).
  def accessible_warehouse_ids(permissions)
    raise ArgumentError, "name the permission(s) this warehouse check is about" if Array(permissions).empty?

    current_user.inventory_warehouse_ids(*Array(permissions))
  end
  helper_method :accessible_warehouse_ids

  # The warehouse a product search / barcode lookup is scoped to — the
  # Products index's warehouse context, sent as params[:warehouse_id] — or
  # nil when none was sent (the pickers of document forms: the business
  # catalogue, as before). Resolved like the index's own selector, within the
  # viewer's Products reach (accessible_warehouses); any other id returns
  # :unreachable, so the parameter can only narrow a result, never reveal
  # another warehouse's exclusions.
  def requested_product_list_warehouse
    return if params[:warehouse_id].blank?

    accessible_warehouses(Inventory::WarehousePermissions::PRODUCT_STOCK).find_by(id: params[:warehouse_id]) || :unreachable
  end

  # One inventory document, looked up for `operations` (P2, D-1 option A):
  # within the user's business, through the document's view permissions OR
  # those operations' own permissions, each with its own warehouse scope
  # (Inventory::WarehousePermissions.lookup). 404 otherwise. Finding it
  # authorizes nothing — the caller still authorizes the action, and the
  # workflow service re-checks the operation and its scope.
  def find_inventory_document(model, document, *operations, id: params[:id], includes: [])
    permissions = Inventory::WarehousePermissions.lookup(document, *operations)
    Pundit::PolicyFinder.new(model).scope!.new(current_user, model).resolve_for(permissions).includes(includes).find(id)
  end

  # (Product pickers search on demand — Inventory::ProductPickerSearch — so no
  # page builds the whole catalogue as <option>s any more.)

  # Refuses a write whose warehouse is outside `permissions`' scope. Pass every
  # warehouse id the document touches (e.g. both ends of a transfer).
  def ensure_warehouses_accessible!(*warehouse_ids, permissions:)
    allowed = accessible_warehouse_ids(permissions)
    return if allowed.nil?

    allowed = allowed.map(&:to_s)
    given   = warehouse_ids.compact.map(&:to_s)
    raise Pundit::NotAuthorizedError if given.empty? || (given - allowed).any?
  end

  # Product thumbnails (ProductThumbnailHelper) read only preloaded images:
  # preload them for exactly the products a page is about to list — three
  # queries, whatever the count (images, attachments, blobs). Report services stay untouched.
  def preload_product_images(products)
    # By object, not id: the same product may come as separate objects from
    # different reports, and each one must be marked loaded.
    records = Array(products).compact.uniq(&:object_id)
    ActiveRecord::Associations::Preloader.new(records: records, associations: Product::IMAGE_PRELOAD).call if records.any?
    products
  end

  # Document forms with searchable product pickers render only each line's
  # SELECTED product (the catalogue is searched on demand): load those with
  # their barcodes and images in one go — never one query per line.
  def preload_line_products(lines)
    records = Array(lines).select(&:product_id)
    return if records.empty?

    ActiveRecord::Associations::Preloader.new(
      records: records, associations: { product: [ :product_barcodes, Product::IMAGE_PRELOAD ] }
    ).call
  end

  # The one product payload of the searchable product pickers and the barcode
  # scanner (product-combobox / lib/product_option.js): everything a line's
  # existing listeners read from the product's <option>. Images / barcodes
  # should be preloaded by the caller.
  helper_method :product_picker_json

  def product_picker_json(product)
    barcodes = product.product_barcodes.map(&:barcode)
    { id: product.id, name: product.name, sku: product.sku, barcode: product.barcode, barcodes: barcodes,
      default_supplier_id: product.default_supplier_id,
      thumb: helpers.product_thumbnail_url(product, preloaded_only: true) }
  end

  # Eligible Purchase Request responsible employees (purchasing permission +
  # active custody account) for the request form, the Low Stock review modal
  # and the assign action — decided by Finance & Sales.
  def load_responsible_options
    @responsible_options = Inventory::PurchaseRequestAdvanceEffects.responsible_employee_options(actor: current_user)
  end
end
