class ProductPolicy < ApplicationPolicy
  # view_products: read-only catalogue (2026-11-29); manage_inventory keeps
  # its reach. Stock value / cost: view_stock_valuation (ProductsController).
  def index?   = can?(:view_products) || can?(:manage_inventory)
  def show?    = index?

  # The product PICKERS (search by name / SKU / barcode, returning only the
  # picker payload — id, name, SKU, barcodes, thumbnail; no stock figures, no
  # catalogue pages): anyone who may browse the catalogue, and anyone whose
  # operation needs to pick products — Stock Issue creation, Quick Issue,
  # Stock Transfer creation and pending-transfer editing — so those operation
  # permissions do not have to require a catalogue view.
  def pick? = index? || Inventory::StockIssueAuthorization.permits?(user, :create) ||
              Inventory::StockIssueQuickIssue.permitted?(user) ||
              Inventory::StockTransferAuthorization.permits?(user, :create) ||
              Inventory::StockTransferAuthorization.permits?(user, :edit_pending)
  def create?  = can?(:manage_inventory) || can?(:manage_products)
  def update?  = create?
  def archive? = create?
  def restore? = create?
  # Upload, reorder, choose the primary image of, or remove product images
  # (Inventory::ProductGalleryUpdater) — the product editors.
  def manage_images? = create?
  def destroy? = create?

  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.for_business(user.business)
    end
  end
end
