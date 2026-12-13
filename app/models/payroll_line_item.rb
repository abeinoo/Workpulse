class PayrollLineItem < ApplicationRecord
  belongs_to :payroll_entry
  belongs_to :reviewed_by, class_name: "User", optional: true
  belongs_to :deduction_waived_by, class_name: "User", optional: true
  belongs_to :addition_cancelled_by, class_name: "User", optional: true

  ITEM_TYPES = %w[
    late_penalty early_leave_penalty overtime advance_deduction obligation_deduction
    insurance_deduction
    cash_incentive commission
    penalty manual_deduction manual_adjustment
  ].freeze
  # System-generated attendance items are auto-approved.
  # Manager-submitted positive types start as pending_review (unless already_paid, which auto-approves).
  # already_paid items skip review — the money is already out the door.
  REVIEW_REQUIRED_TYPES = %w[commission cash_incentive penalty manual_deduction].freeze

  enum :item_type, {
    late_penalty:         "late_penalty",
    early_leave_penalty:  "early_leave_penalty",
    overtime:             "overtime",
    advance_deduction:    "advance_deduction",
    obligation_deduction: "obligation_deduction",
    insurance_deduction:  "insurance_deduction",
    cash_incentive:       "cash_incentive",
    commission:           "commission",
    penalty:              "penalty",
    manual_adjustment:    "manual_adjustment",
    manual_deduction:     "manual_deduction"
  }

  attribute :review_status, :string, default: "approved"
  attribute :reviewed_at,   :datetime
  attribute :review_notes,  :text

  enum :review_status, {
    pending_review: "pending_review",
    approved:       "approved",
    rejected:       "rejected",
    waived:         "waived"
  }

  validates :item_type, :amount, :review_status, presence: true
  # A finalized or paid period's line items are history: none is added,
  # changed or removed (PayrollEntry::FROZEN_WHILE_LOCKED is the entry-side
  # twin). Every payroll service already refuses locked periods; this is the
  # backstop for any caller that does not.
  # A save of a persisted item that changes nothing writes nothing, so it is
  # not checked.
  validate :period_not_locked, if: -> { new_record? || changed? }
  before_destroy :refuse_destroy_while_locked

  def addition?
    amount.to_f >= 0
  end

  def deduction?
    amount.to_f < 0
  end

  def reviewable?
    REVIEW_REQUIRED_TYPES.include?(item_type)
  end

  # True when this line item was materialised from a PayrollAdjustment (manager-
  # submitted bonus/commission/penalty/deduction) rather than system-generated
  # from attendance. Only these carry a human creator for the approval rule.
  def adjustment_sourced?
    source_type == "PayrollAdjustment"
  end

  def source_adjustment
    return @source_adjustment if defined?(@source_adjustment)

    @source_adjustment = adjustment_sourced? ? PayrollAdjustment.find_by(id: source_id) : nil
  end

  # The user who created the underlying adjustment, or nil for system-generated
  # items. Feeds the creator != approver clause of Payroll::AdjustmentApproval.
  def source_creator
    source_adjustment&.created_by
  end

  # ── Deduction waiver layer ──────────────────────────────────────────────────
  # A payroll-level layer (distinct from the review_status workflow) that lets a
  # payroll user excuse a deduction without touching its source record.
  # `deduction_waived` is the boolean column, shared by every waivable type.
  #
  # Which deduction types are actually waivable is an explicit business-rule
  # allowlist, not "every deduction" — insurance/advance/obligation deductions
  # are deliberately excluded until a decision is made to support waiving them.
  # This is the ONLY place that decision is made; the persistence layer
  # (Payroll::DeductionWaiverPersistence) treats every allowlisted type
  # identically and has no type-specific logic of its own.
  WAIVABLE_DEDUCTION_TYPES = %w[
    late_penalty early_leave_penalty manual_adjustment manual_deduction penalty
  ].freeze

  scope :manual_deductions,        -> { where(item_type: "manual_deduction") }
  scope :waived_deductions,        -> { manual_deductions.where(deduction_waived: true) }
  scope :active_manual_deductions, -> { manual_deductions.where(deduction_waived: false) }

  # Whether a line item has any monetary effect right now — the single
  # predicate every payroll total (per-entry or period-wide) is built on.
  # Mirrors PayrollEntry#recalculate_totals!'s `active` selection exactly
  # (approved, not waived, and not cancelled — deduction_waived/addition_cancelled
  # are only ever true for their respective eligible types, so each is a no-op
  # filter for every other type). A pending_review or rejected item exists for
  # display only and never contributes to a total. Used by
  # Payroll::PeriodFinancialSummary for period-wide SQL aggregation without
  # duplicating this rule.
  scope :financially_active, -> { where(review_status: "approved", deduction_waived: false, addition_cancelled: false) }

  def deduction_waivable?
    deduction? && WAIVABLE_DEDUCTION_TYPES.include?(item_type)
  end

  # Human-facing waiver state for display: "waived" or "active".
  def waiver_status
    deduction_waived? ? "waived" : "active"
  end

  # ── Addition/bonus cancellation layer ───────────────────────────────────────
  # Mirrors the deduction waiver layer above, for the "الإضافات والمكافآت"
  # section: a payroll-level layer that lets a payroll user cancel an addition
  # without touching its source record. Unlike a waiver, cancellation is
  # terminal — there is no restore action, per the audit requirement that a
  # cancelled addition never re-enters the calculation.
  #
  # Unlike the deduction waiver layer, there is no type allowlist here: every
  # item shown in the "الإضافات والمكافآت" section must be cancellable,
  # including system-generated ones (overtime), not just manager-submitted
  # bonuses (cash_incentive, commission). That section is built from exactly
  # `addition?` (PayrollEntriesController#show's `@additions` selection), so
  # cancellability mirrors that same predicate — never a hardcoded type list.
  # Every deduction-shaped type (penalties, manual_deduction, advance/obligation/
  # insurance deductions) is `amount < 0` and therefore never `addition?`, so
  # this can never make a deduction cancellable through this layer.
  def addition_cancellable?
    addition?
  end

  # Human-facing cancellation state for display: "cancelled" or "active".
  def addition_status
    addition_cancelled? ? "cancelled" : "active"
  end

  # Stable identity for matching a waived line item across a rebuild that
  # destroys and recreates it (and its id) from scratch. Prefers the source
  # record's id, which is stable for every waivable type except the absence
  # deduction (manual_adjustment), which has no source record at all — there
  # is at most one per entry, so the item_type alone is a safe key there.
  def waiver_identity
    source_id.present? ? [ item_type, source_id ] : [ item_type ]
  end

  private

  def period_not_locked
    errors.add(:base, :period_locked) if stored_period_locked?
  end

  def refuse_destroy_while_locked
    return unless stored_period_locked?

    errors.add(:base, :period_locked)
    throw :abort
  end

  # The period of the entry the item belongs to as stored (or, for a new item,
  # as given), so re-pointing an item away from a locked entry is refused too.
  # Read from the database every time (never a loaded association, which may
  # be stale), as one indexed EXISTS lookup.
  def stored_period_locked?
    entry_id = new_record? ? payroll_entry_id : payroll_entry_id_was
    return false if entry_id.nil?

    PayrollPeriod.where(status: PayrollPeriod::LOCKED_STATUSES,
                        id: PayrollEntry.where(id: entry_id).select(:payroll_period_id)).exists?
  end
end
