class StockIssue < ApplicationRecord
  include RequiresActiveWarehouse
  include ImmutableDocument
  include Voidable

  # The approval + physical-issuance workflow, shared by EVERY creation path
  # (manual form, CSV/Excel import): draft -> pending_approval -> approved ->
  # issued, with pending_approval -> rejected and draft/approved -> cancelled
  # as the alternate paths. "draft" is the entry state for a manually-created
  # issue (awaiting submission) and for an import still being resolved (a
  # single issue created up front, items appended as each import row
  # resolves); a finished import is submitted straight to pending_approval
  # (see Inventory::Imports::StockIssueImporter / StockIssueImportBatchCompleter)
  # — it never skips approval. "issued" is the only state where inventory has
  # actually moved, and it is reachable ONLY from "approved" (see
  # Inventory::StockIssueConfirmationService / StockIssuePoster, and the
  # #issued_only_from_approved validation below) — approval alone never
  # deducts stock. rejected/cancelled are terminal; there is no transition
  # back out of them. pending_approval/approved -> draft happens only when the
  # issue is edited (Inventory::StockIssueEditor).
  enum :status, { draft: "draft", pending_approval: "pending_approval", approved: "approved",
                  rejected: "rejected", issued: "issued", cancelled: "cancelled" }

  # Lines/header may change only before stock has moved. Editing a
  # pending_approval or approved issue returns it to draft (see
  # Inventory::StockIssueEditor) — it must be resubmitted and approved again;
  # no earlier submission or approval counts for the new lines. Issued
  # (stock moved — void instead), rejected and cancelled are never editable.
  EDITABLE_STATUSES = %w[draft pending_approval approved].freeze
  # Statuses an edit sends back to draft.
  REOPENED_BY_EDIT_STATUSES = %w[pending_approval approved].freeze

  # Which workflow produced the issue: the standard Create -> Submit ->
  # Approve -> Confirm path, or a Quick Issue (Inventory::StockIssueQuickIssue,
  # posted immediately in one transaction).
  WORKFLOWS = %w[standard quick_issue].freeze
  # The fixed Quick Issue reasons — one per Quick Issue transaction, never
  # per line, never editable by users. "other" requires a description. Not
  # Stock Adjustment reasons (an adjustment is a separate workflow).
  QUICK_ISSUE_REASONS = %w[internal_use damaged expired lost other].freeze
  # How the warehouse was chosen. "selected": by the user, from the warehouses
  # they are authorized to use (Inventory::IssueWarehouseReach) — every new
  # Standard Stock Issue and Quick Issue, and every issue created before the
  # withdrawn branch-warehouse rule. "branch_warehouse": HISTORICAL ONLY — an
  # issue created while that rule applied (warehouse resolved from a consuming
  # branch); kept as recorded, never written for a new issue.
  WAREHOUSE_SOURCES = %w[selected branch_warehouse].freeze

  belongs_to :business
  belongs_to :warehouse
  include OperationalWarehouseReference
  operational_warehouse :warehouse # never the system transit warehouse
  # Cost attribution for branch profitability / consumption reports (copied to
  # each OUT movement by Inventory::StockIssuePoster). NOT a user input and not
  # required: a new issue takes it from its warehouse
  # (#assign_cost_attribution_branch — the branch a branch warehouse belongs
  # to; nil for a central or other non-branch warehouse = unattributed).
  # Historical issues keep the consuming branch recorded when they were created.
  belongs_to :branch, optional: true
  belongs_to :created_by,   class_name: "User", optional: true
  belongs_to :submitted_by, class_name: "User", optional: true
  belongs_to :approved_by,  class_name: "User", optional: true
  belongs_to :rejected_by,  class_name: "User", optional: true
  belongs_to :issued_by,    class_name: "User", optional: true
  belongs_to :cancelled_by, class_name: "User", optional: true

  has_many :items, class_name: "StockIssueItem", dependent: :destroy
  has_many :inventory_movements, as: :source, dependent: :destroy
  # The in-progress CSV import this draft belongs to, if any — used only to
  # keep an import-in-progress draft out of the normal index (see
  # .excluding_incomplete_imports). nil for every normal, human-workflow issue.
  has_one :import_batch, class_name: "StockIssueImportBatch", dependent: nil

  accepts_nested_attributes_for :items,
                                allow_destroy: true,
                                reject_if:     ->(attrs) { attrs[:product_id].blank? }

  # issue_number is assigned in before_create (see #assign_issue_number) — the
  # DB's NOT NULL + unique index are the hard guards, so only
  # uniqueness-when-present is validated here (mirrors StockCount#count_number).
  validates :issue_number, uniqueness: { scope: :business_id, case_sensitive: false }, allow_nil: true
  validates :issued_on, presence: true
  # A draft may sit with zero items while the user resolves import errors —
  # the item requirement only applies once it's actually being submitted or
  # posted. A cancelled issue is exempt too: cancellation is only ever reached
  # from draft or approved (see Inventory::StockIssueCancellation), and a
  # draft cancelled before any item was ever added must still be a valid,
  # terminal record — nothing was going to be issued anyway.
  validate  :has_at_least_one_item, unless: -> { draft? || cancelled? }
  validate  :branch_in_same_business
  validate  :warehouse_in_same_business, if: :will_save_change_to_warehouse_id?
  # Inactive warehouse: no new issue, no move into one, no submission,
  # approval or confirmation (RequiresActiveWarehouse).
  requires_active_warehouse :warehouse, transitions: { status: %w[pending_approval approved issued] }
  validate  :issued_only_from_approved, if: -> { will_save_change_to_status?(to: "issued") }
  # Quick Issue reason (mirrors the DB checks): required for a Quick Issue,
  # from the fixed list; "other" needs a description; fixed once written.
  validates :workflow, inclusion: { in: WORKFLOWS }
  validates :issue_reason, inclusion: { in: QUICK_ISSUE_REASONS }, allow_nil: true
  validates :issue_reason, presence: true, if: :quick_issue?
  validates :issue_reason_note, presence: true, if: -> { issue_reason == "other" }
  validate  :issue_reason_unchanged, on: :update
  # A Quick Issue carries exactly ONE product (Inventory::StockIssueQuickIssue).
  # Checked when it is created only: Quick Issues recorded before this rule
  # keep their lines and stay valid through any later save.
  validate  :quick_issue_single_product, on: :create, if: :quick_issue?
  validates :warehouse_source, inclusion: { in: WAREHOUSE_SOURCES }

  # Cost attribution (2026-12-02) — the source warehouse and the beneficiary
  # branch are separate facts. Set only by Inventory::IssueAttribution:
  #   warehouse_owner  branch-owned source → its owning branch (no choice)
  #   beneficiary      central / non-branch source → an active branch chosen
  #   unallocated      central / non-branch source, chosen explicitly, with a
  #                    mandatory unallocated_reason
  #   nil              recorded before these rules (legacy) — never back-filled
  # Mirrored by the database (stock_issues_cost_attribution_* check constraints,
  # stock_issues_attribution_matches_source / _frozen triggers).
  COST_ATTRIBUTIONS = %w[warehouse_owner beneficiary unallocated].freeze
  validates :cost_attribution, inclusion: { in: COST_ATTRIBUTIONS }, allow_nil: true
  validate  :cost_attribution_shape
  # Once issued, the beneficiary and its attribution never change.
  validate  :attribution_unchanged_once_issued, on: :update

  before_create :assign_issue_number

  scope :for_business,  ->(business)     { where(business: business) }
  scope :recent,        -> { order(issued_on: :desc, id: :desc) }
  scope :for_warehouse, ->(warehouse_id) { where(warehouse_id: warehouse_id) if warehouse_id.present? }
  scope :for_branch,    ->(branch_id)    { where(branch_id: branch_id) if branch_id.present? }
  scope :on_or_after,   ->(date)         { where(issued_on: date..) if date.present? }
  scope :on_or_before,  ->(date)         { where(issued_on: ..date) if date.present? }

  # Guarded against unknown values, same as GoodsReceipt's for_approval_status.
  scope :for_status,      ->(status)         { where(status: status) if status.present? && statuses.key?(status) }
  scope :for_creator,     ->(user_id)        { where(created_by_id: user_id) if user_id.present? }
  scope :for_approver,    ->(user_id)        { where(approved_by_id: user_id) if user_id.present? }
  scope :for_issuer,      ->(user_id)        { where(issued_by_id: user_id) if user_id.present? }

  # A draft still tied to an in-progress CSV import isn't a real document yet
  # (see StockIssueImportBatch) — it's reachable only from its batch page,
  # never from the normal stock-issues list.
  scope :excluding_incomplete_imports, -> {
    where.not(id: StockIssueImportBatch.draft.select(:stock_issue_id))
  }

  # Issue #, warehouse, (historical) branch, or a product's SKU/name on any line.
  scope :search, ->(term) {
    return all if term.blank?

    t = "%#{term.to_s.strip.downcase}%"
    left_joins(:branch, :warehouse).where(
      "LOWER(stock_issues.issue_number) LIKE :t OR LOWER(branches.name) LIKE :t OR LOWER(warehouses.name) LIKE :t OR " \
      "EXISTS (SELECT 1 FROM stock_issue_items sii JOIN products p ON p.id = sii.product_id " \
      "WHERE sii.stock_issue_id = stock_issues.id AND (LOWER(p.sku) LIKE :t OR LOWER(p.name) LIKE :t))",
      t: t
    )
  }

  # Posted: the frozen ledger total. Not yet posted: an estimate at current
  # average cost (see StockIssueItem#effective_unit_cost); lines whose cost is
  # unavailable contribute nothing — flagged via #cost_unavailable?.
  def total_value
    items.sum { |item| item.effective_total_cost || 0 }
  end

  # Optimistic-concurrency token for the edit form: the row's updated_at at the
  # moment the form was rendered. Inventory::StockIssueEditor refuses a save
  # whose token no longer matches (someone else saved in between) instead of
  # silently overwriting the newer lines. Every successful edit touches the
  # row, so line-only changes advance it too.
  def lock_token
    updated_at&.utc&.iso8601(6)
  end

  def cost_estimated?
    !issued?
  end

  def quick_issue? = workflow == "quick_issue"

  # Recorded before the attribution rules (2026-12-02): no cost_attribution.
  def legacy_attribution? = cost_attribution.nil?

  # Sets the cost-attribution branch from the warehouse — for a new issue, or
  # when an edit changes the warehouse; a historical issue whose warehouse is
  # unchanged keeps the branch it was recorded with.
  def assign_cost_attribution_branch
    return unless new_record? || will_save_change_to_warehouse_id?

    source = Warehouse.find_by(id: warehouse_id, business_id: business_id)
    self.branch_id = (source.branch_id if source&.kind_branch?)
  end

  def cost_unavailable?
    items.any?(&:cost_unavailable?)
  end

  # ImmutableDocument's before_destroy is unconditional by default (it applies
  # to every other posted inventory document, which is exactly right for
  # them); a stock issue is the one document type with a genuine pre-workflow
  # draft state that's safe to delete outright — nothing has been submitted,
  # approved, or posted yet.
  def destroyable_as_draft?
    draft?
  end

  # Compensating movements that undo this issue: return the issued quantity to
  # the warehouse it was taken from.
  def reversal_entries
    items.map do |item|
      { product: item.product, warehouse: warehouse,
        direction: :in, quantity: item.quantity, unit_cost: item.unit_cost }
    end
  end

  private

  def assign_issue_number
    self.issue_number ||= Inventory::NumberSequencer.new(business, :stock_issue).next_number
  end

  def has_at_least_one_item
    errors.add(:base, :no_items) if items.reject(&:marked_for_destruction?).empty?
  end

  def quick_issue_single_product
    errors.add(:base, :quick_issue_single_product) unless items.reject(&:marked_for_destruction?).size == 1
  end

  def cost_attribution_shape
    return if cost_attribution.nil? && unallocated_reason.nil?

    if cost_attribution == "unallocated"
      errors.add(:branch_id, :present) if branch_id.present?
      errors.add(:unallocated_reason, :blank) if unallocated_reason.to_s.strip.empty?
    else
      errors.add(:branch_id, :blank) if cost_attribution.present? && branch_id.blank?
      errors.add(:unallocated_reason, :present) if unallocated_reason.present?
    end
  end

  def attribution_unchanged_once_issued
    return unless status_in_database == "issued"

    %i[branch_id cost_attribution unallocated_reason].each do |attribute|
      errors.add(attribute, :immutable) if will_save_change_to_attribute?(attribute)
    end
  end

  def issue_reason_unchanged
    %i[workflow issue_reason issue_reason_note warehouse_source].each do |attribute|
      errors.add(attribute, :immutable) if will_save_change_to_attribute?(attribute)
    end
  end

  # Hard invariant behind the approval gate: stock may only be deducted for a
  # persisted, approved issue. Refuses any save that moves an issue to
  # "issued" from anything else (a new record, draft, pending_approval, …),
  # whatever the caller.
  def issued_only_from_approved
    errors.add(:base, :not_approved) unless status_in_database == "approved"
  end

  def branch_in_same_business
    return if branch.nil? || business_id.nil?

    errors.add(:branch, :invalid) if branch.business_id != business_id
  end

  # The warehouse id comes straight from form params — never trust one that
  # belongs to another business (IP-1).
  def warehouse_in_same_business
    return if warehouse.nil? || business_id.nil?

    errors.add(:warehouse_id, :other_business) if warehouse.business_id != business_id
  end
end
