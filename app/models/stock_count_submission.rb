# One physical count a person submitted for a product on a stock count — the
# append-only count history (see db/migrate/20261130140000). Written only by
# Inventory::StockCountSubmissionWriter, never updated or deleted (the model is
# read-only once saved; the database trigger stock_count_submissions_guard
# refuses UPDATE / DELETE).
#
# The latest revision of an item is its current count, mirrored on the
# StockCountItem row and the only quantity the screens show; earlier
# revisions (the person changed the quantity — kind "recount") are kept for
# audit and integrity only.
class StockCountSubmission < ApplicationRecord
  KINDS   = %w[count recount].freeze
  SOURCES = %w[screen sheet import].freeze

  belongs_to :business
  belongs_to :stock_count
  belongs_to :stock_count_item
  belongs_to :product
  belongs_to :warehouse
  belongs_to :submitted_by, class_name: "User"

  validates :kind,   inclusion: { in: KINDS }
  validates :source, inclusion: { in: SOURCES }
  validates :revision, numericality: { only_integer: true, greater_than: 0 }
  validates :counted_quantity, numericality: { greater_than_or_equal_to: 0 }
  validates :system_quantity, :difference, :submitted_at, presence: true

  scope :chronological, -> { order(:revision) }

  def recount? = kind == "recount"

  def readonly? = persisted? || super

  # The baseline recomputed from the ledger at this submission's position:
  # equals system_quantity, however many movements were posted afterwards.
  def reconstructed_system_quantity
    return 0.to_d if ledger_position.nil?

    InventoryMovement.where(warehouse_id: warehouse_id, product_id: product_id)
                     .where(id: ..ledger_position)
                     .pick(Arel.sql(Inventory::StockLevels::SIGNED_SUM)).to_d
  end

  before_destroy { raise ActiveRecord::ReadOnlyRecord, "stock count submissions are append-only" }
end
