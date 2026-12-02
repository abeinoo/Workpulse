# A product's availability in ONE warehouse, with that warehouse's own
# low-stock settings. One row per (product, warehouse):
#
#   no row             Not Configured — the product is not used there
#   status "active"    Active — used there; low_stock_level / reorder_quantity /
#                      receive_low_stock_notification / exclude_from_low_stock_alerts
#                      apply to that warehouse only
#   status "inactive"  Inactive — no longer used there; the settings are kept
#                      so a reactivation restores them (status_changed_*; status_reason
#                      when one was given — required to deactivate, never asked to exclude)
#
# There is no product-wide default: a warehouse without a row never inherits
# another warehouse's values (products have no stock settings).
#
# Low-stock detection (2026-12-02) has ONE rule, #low_stock_at?, read by every
# surface (LowStockQuery, AvailabilityFigures, TransferReplenishment): an Active
# pair not excluded from low-stock alerts is low when the quantity is at or
# below its threshold. A threshold of 0 takes part like any other (stock at 0
# or below is low); leaving a pair out is the explicit
# exclude_from_low_stock_alerts flag, independent of the threshold, of the
# pair's status (warehouse exclusion) and of inventory tracking.
# receive_low_stock_notification controls dashboard notification surfaces only
# — never detection.
#
# State changes go through Inventory::ProductAvailabilityManager (audited).
class ProductWarehouseSetting < ApplicationRecord
  STATUSES = %w[active inactive].freeze

  belongs_to :product
  belongs_to :warehouse
  include OperationalWarehouseReference
  operational_warehouse :warehouse # never the system transit warehouse
  belongs_to :business
  belongs_to :status_changed_by, class_name: "User", optional: true
  belongs_to :created_by,        class_name: "User", optional: true
  belongs_to :updated_by,        class_name: "User", optional: true

  enum :status, STATUSES.index_with(&:itself), prefix: true, validate: true

  before_validation :inherit_business_from_product

  validates :warehouse_id, uniqueness: { scope: :product_id }
  validates :low_stock_level, :reorder_quantity,
            numericality: { greater_than_or_equal_to: 0 }
  validate :warehouse_in_same_business
  validate :business_matches_product
  validate :inactive_row_unchanged, on: :update

  # An Inactive row is never deleted: without it the pair would read as Not
  # Configured and incoming stock would no longer be refused (backstop for
  # nested attributes; the product form never submits Inactive rows).
  before_destroy :refuse_destroying_inactive_row

  scope :for_business, ->(business) { where(business_id: business.respond_to?(:id) ? business.id : business) }

  # Rows that take part in low-stock detection (SQL form of #low_stock_monitored?).
  scope :low_stock_monitored, -> { where(status: "active", exclude_from_low_stock_alerts: false) }

  def low_stock_monitored? = status_active? && !exclude_from_low_stock_alerts?

  # The low-stock rule: quantity (on hand, or a transfer's stock position) at
  # or below the threshold — 0 included — on a monitored row.
  def low_stock_at?(quantity) = low_stock_monitored? && quantity.to_d <= low_stock_level.to_d

  private

  # While a row stays Inactive its warehouse and kept settings don't change
  # (reactivation restores them); the status change itself may carry them.
  def inactive_row_unchanged
    return unless status_in_database == "inactive" && !will_save_change_to_status?

    frozen = %w[product_id warehouse_id business_id low_stock_level reorder_quantity receive_low_stock_notification
                exclude_from_low_stock_alerts]
    errors.add(:base, :inactive_row_locked) if frozen.any? { |attr| will_save_change_to_attribute?(attr) }
  end

  def refuse_destroying_inactive_row
    return unless status_in_database == "inactive"

    errors.add(:base, :inactive_row_locked)
    throw :abort
  end

  def inherit_business_from_product
    self.business_id ||= product&.business_id
  end

  def warehouse_in_same_business
    return if warehouse.nil? || product.nil?
    errors.add(:warehouse_id, :different_business) if warehouse.business_id != product.business_id
  end

  def business_matches_product
    return if product.nil? || business_id.nil?
    errors.add(:business_id, :different_business) if business_id != product.business_id
  end
end
