class PayrollEntry < ApplicationRecord
  belongs_to :payroll_period
  belongs_to :user
  belongs_to :overtime_overridden_by, class_name: "User", optional: true
  has_many   :payroll_line_items, dependent: :destroy
  # Payment withheld under a salary hold (never deleted; paid periods only).
  has_many   :salary_payment_withholdings, dependent: :restrict_with_exception

  STATUSES = %w[draft approved disputed].freeze
  # How a manager entered an overtime override (see migration for semantics).
  OVERTIME_OVERRIDE_MODES = %w[minutes amount].freeze

  enum :status, { draft: "draft", approved: "approved", disputed: "disputed" }

  # Entries in finalized or paid periods — the only entries employees may see.
  scope :employee_visible, -> {
    joins(:payroll_period).where(payroll_periods: { status: %w[finalized paid] })
  }

  validates :user_id, uniqueness: { scope: :payroll_period_id }
  validates :base_salary, :net_salary, presence: true
  validates :working_days, :days_worked,
            numericality: { greater_than_or_equal_to: 0 }
  # The basic salary breakdown (Payroll::BasicSalaryCalculator) is the record of
  # how a payable base_salary was built: recalculations replace it while the
  # period is editable; once it is finalized or paid it never changes.
  validate :salary_breakdown_frozen_while_locked, on: :update, if: :salary_breakdown_changed?
  # The money an entry pays is frozen once its period is finalized or paid: a
  # correction is an adjustment in an open period, never a direct edit. Every
  # payroll service already refuses locked periods; this is the backstop for
  # any caller that does not (console, jobs, a future endpoint).
  FROZEN_WHILE_LOCKED = %w[
    base_salary net_salary salary_type working_days days_worked
    total_bonuses total_deductions total_overtime already_paid_total
    advances_deducted obligations_deducted
    calculated_overtime_minutes calculated_overtime_pay approved_overtime_minutes approved_overtime_pay
    overtime_override_mode insured employee_insurance_amount employer_insurance_amount
    payroll_period_id user_id
  ].freeze
  validate :money_frozen_while_locked, on: :update

  delegate :branch_id, :period_label, :draft?, to: :payroll_period, prefix: false, allow_nil: true

  def gross_salary
    base_salary + total_overtime + total_bonuses
  end

  # ── Overtime override ──────────────────────────────────────────────────────
  # The override layer never touches attendance or overtime line items. It only
  # decides how much of the system-calculated overtime is actually payable.
  # total_overtime is kept equal to the payable figure so every downstream
  # consumer (gross/net/reports/snapshot) reflects the override automatically.
  def overtime_overridden?
    overtime_override_mode.present?
  end

  # Payable overtime minutes — the approved value when overridden, else calculated.
  def payable_overtime_minutes
    overtime_overridden? ? approved_overtime_minutes.to_i : calculated_overtime_minutes.to_i
  end

  # Payable overtime money — kept in sync with total_overtime by recalculate_totals!.
  def payable_overtime_pay
    overtime_overridden? ? approved_overtime_pay.to_f : calculated_overtime_pay.to_f
  end

  # How much overtime pay was withheld by the override (>= 0). Drives reports.
  def overtime_difference
    (calculated_overtime_pay.to_f - payable_overtime_pay).round(2)
  end

  # Resolves the payable overtime pay for a given calculated pay, honouring the
  # override mode. "amount" overrides are absolute; "minutes" overrides scale the
  # calculated pay pro-rata at the period's blended overtime rate.
  def resolve_overtime_pay(calculated_pay)
    return calculated_pay.to_f.round(2) unless overtime_overridden?

    case overtime_override_mode
    when "amount"  then approved_overtime_pay.to_f.round(2)
    when "minutes" then prorated_overtime_pay(calculated_pay, approved_overtime_minutes)
    else calculated_pay.to_f.round(2)
    end
  end

  def prorated_overtime_pay(calculated_pay, minutes)
    return 0.0 if calculated_overtime_minutes.to_i.zero?
    (calculated_pay.to_f * minutes.to_i / calculated_overtime_minutes.to_i).round(2)
  end

  # ── Needs-review dirty tracking ─────────────────────────────────────────────
  # The fields that make up "the payroll-visible result" for an employee. Used
  # to detect whether a recalculation actually changed anything payable, so a
  # no-op recompute (e.g. re-saving attendance with no effect on pay) never
  # flips needs_review. Deliberately mirrors the set of fields EntryCalculator
  # and recalculate_totals! write to.
  FINANCIAL_SNAPSHOT_ATTRIBUTES = %w[
    base_salary salary_type total_deductions total_overtime total_bonuses
    already_paid_total advances_deducted obligations_deducted net_salary
    insured employee_insurance_amount employer_insurance_amount insurance_number
  ].freeze

  def financial_snapshot
    attributes.slice(*FINANCIAL_SNAPSHOT_ATTRIBUTES)
  end

  # Flags this entry for re-review when the payroll-visible result actually
  # changed since `previous` was captured. This is only a visual aid for the
  # existing Branch Review workflow — it is never itself a lock or an
  # approval state, and it is never set once the period is locked (Finalize
  # freezes the result, not the flag).
  def mark_needs_review!(previous)
    return if needs_review? || payroll_period.locked?
    return if financial_snapshot == previous

    update_column(:needs_review, true)
  end

  BONUS_TYPES = %w[cash_incentive commission].freeze

  def total_adjustments
    total_bonuses - already_paid_total - total_deductions - advances_deducted - obligations_deducted
  end

  # ── Manual deduction waiver reporting ───────────────────────────────────────
  # The approved manual-deduction line items for this entry. Both active and
  # waived ones — the waiver layer decides which are actually applied.
  def approved_manual_deduction_items
    payroll_line_items.select { |li| li.manual_deduction? && li.approved? }
  end

  # Sum of manual deductions that have been waived (excluded from net salary).
  def waived_deductions_total
    approved_manual_deduction_items.select(&:deduction_waived?).sum { |li| li.amount.abs }.round(2)
  end

  # What manual deductions would total with NO waivers applied.
  def original_manual_deductions_total
    approved_manual_deduction_items.sum { |li| li.amount.abs }.round(2)
  end

  # What is actually deducted after waivers (the part the employee still pays).
  def applied_manual_deductions_total
    (original_manual_deductions_total - waived_deductions_total).round(2)
  end

  # True when at least one manual deduction on this entry has been waived.
  def any_deduction_waived?
    approved_manual_deduction_items.any?(&:deduction_waived?)
  end

  # Recomputes stored totals from current approved line items.
  # already_paid bonuses appear in total_bonuses (gross picture) but are also
  # stored in already_paid_total and subtracted from net_salary so the employee
  # is not paid twice.
  def recalculate_totals!
    previous_snapshot = financial_snapshot

    items  = payroll_line_items.reload
    active = items.select(&:approved?)

    non_financial = ->(li) { li.advance_deduction? || li.obligation_deduction? }
    # Waived manual deductions stay on the entry (visible + audited) but are excluded
    # from the payable figure, so net salary rises by the waived amount automatically.
    deductions    = active.reject(&non_financial).reject(&:deduction_waived?).select(&:deduction?).sum { |li| li.amount.abs }
    # Raw system overtime from attendance line items (the source of truth).
    # A cancelled overtime item is excluded here just like a cancelled bonus —
    # cancellation means "this addition never contributes to pay," so it drops
    # out of the source-of-truth figure the override math is built on.
    calculated_ot = active.reject(&:addition_cancelled?).select(&:overtime?).sum(&:amount).round(2)
    # An "amount" override is a fixed payable figure chosen by management, but
    # it can never exceed what's actually calculated. If calculated_ot shrinks
    # below it (e.g. an overtime item gets cancelled), clamp the override down
    # to match — mirrors the same `[approved, new_calculated].min` reconciliation
    # Regenerator/EntryRecalculator apply when calculated overtime changes from
    # attendance edits (see #reapply_overtime_override), just triggered here too
    # so every recalculate_totals! caller (including Payroll::AdditionCanceller)
    # gets it for free instead of duplicating the clamp per caller.
    if overtime_overridden? && overtime_override_mode == "amount" && approved_overtime_pay.to_f > calculated_ot
      self.approved_overtime_pay = calculated_ot
    end
    # Payable overtime applies the management override (no-op when not overridden).
    # For "minutes" overrides we re-derive approved_overtime_pay so it stays consistent
    # if the underlying calculated overtime changed.
    overtime      = resolve_overtime_pay(calculated_ot)
    if overtime_overridden? && overtime_override_mode == "minutes"
      self.approved_overtime_pay = overtime
    end
    # ALL non-cancelled bonuses go into total_bonuses — already_paid ones are then
    # separately subtracted. A cancelled addition stays on the entry (visible +
    # audited) but drops out of every total, exactly like a waived deduction.
    non_cancelled_bonuses = active.reject(&:addition_cancelled?).select { |li| BONUS_TYPES.include?(li.item_type) }
    bonuses       = non_cancelled_bonuses.sum(&:amount)
    already_paid  = non_cancelled_bonuses.select(&:already_paid?).sum(&:amount)
    advances      = active.select(&:advance_deduction?).sum { |li| li.amount.abs }
    obligations   = active.select(&:obligation_deduction?).sum { |li| li.amount.abs }

    # net = what still needs to be paid out this cycle
    net = base_salary.to_f + overtime + bonuses - already_paid - deductions - advances - obligations

    update!(
      total_deductions:        deductions.round(2),
      total_overtime:          overtime.round(2),
      calculated_overtime_pay: calculated_ot,
      approved_overtime_pay:   approved_overtime_pay,
      total_bonuses:        bonuses.round(2),
      already_paid_total:   already_paid.round(2),
      advances_deducted:    advances.round(2),
      obligations_deducted: obligations.round(2),
      net_salary:           net.round(2)
    )

    mark_needs_review!(previous_snapshot)
  end

  # ── Basic salary breakdown ──────────────────────────────────────────────────
  # One portion per salary profile in force during the period (amounts are
  # decimal strings summing exactly to base_salary). Empty for entries
  # calculated before the breakdown was recorded.
  def salary_breakdown_portions
    Array(salary_breakdown&.dig("portions"))
  end

  # True when base_salary was built from more than one salary profile — the
  # case where base_salary alone does not explain itself.
  def split_salary?
    salary_breakdown_portions.size > 1
  end

  private

  def salary_breakdown_frozen_while_locked
    errors.add(:salary_breakdown, :locked) if payroll_period&.locked?
  end

  # Checks the period as stored (payroll_period_id_was), so moving an entry out
  # of a locked period is refused too.
  def money_frozen_while_locked
    return unless FROZEN_WHILE_LOCKED.any? { |attribute| attribute_changed?(attribute) }
    return unless PayrollPeriod.where(id: payroll_period_id_was, status: PayrollPeriod::LOCKED_STATUSES).exists?

    errors.add(:base, :period_locked)
  end
end
