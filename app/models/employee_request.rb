class EmployeeRequest < ApplicationRecord
  belongs_to :user
  # Who created / submitted the request — the employee themselves, or an
  # approver acting on their behalf (user_id is who it is FOR). NULL only on
  # requests created before it was recorded (legacy, SEC-P10-1).
  belongs_to :submitted_by,  class_name: "User", optional: true
  belongs_to :reviewed_by,   class_name: "User", optional: true
  belongs_to :cancelled_by,  class_name: "User", optional: true
  has_one    :advance, dependent: :destroy

  REQUEST_TYPES    = %w[salary_advance late_permission early_leave punch_correction].freeze
  CORRECTION_TYPES = %w[missing_check_in missing_check_out wrong_check_in_time wrong_check_out_time].freeze
  STATUSES         = %w[pending approved rejected paid cancelled].freeze

  enum :request_type, { salary_advance: "salary_advance", late_permission: "late_permission",
                        early_leave: "early_leave", punch_correction: "punch_correction" }
  # salary advances:    pending → approved (manager) → paid (accountant/admin, creates Advance)
  # other types:        pending → approved | rejected
  # any cancellable:    pending | approved → cancelled
  enum :status, { pending: "pending", approved: "approved", rejected: "rejected",
                  paid: "paid", cancelled: "cancelled" }
  enum :correction_type, { missing_check_in: "missing_check_in", missing_check_out: "missing_check_out",
                            wrong_check_in_time: "wrong_check_in_time",
                            wrong_check_out_time: "wrong_check_out_time" }, prefix: :correction

  validates :request_type, :requested_for_date, presence: true
  validates :reason, presence: true, unless: :punch_correction?
  # Punch corrections call the reason "Notes" (ملاحظات) on the form and in
  # their error message.
  validate :notes_present, if: :punch_correction?
  validates :amount, presence: true, numericality: { greater_than: 0 }, if: :salary_advance?
  validate :within_advance_limit, on: :create, if: :salary_advance?
  validates :duration_minutes,
            presence: true,
            on: :create,
            if: -> { late_permission? || early_leave? }
  validates :duration_minutes,
            numericality: { only_integer: true, greater_than: 0 },
            allow_nil: true
  validate :within_monthly_permission_limit, on: :create,
           if: -> { late_permission? || early_leave? }
  validate :shift_supports_request_type, if: :late_permission?, on: :create
  # Fingerprint corrections. A request is submitted with the work date's
  # attendance / departure times (blank allowed); the work date's attendance
  # record is read on the server at submission (capture_submitted_attendance)
  # and only the punches that differ are corrected (Requests::PunchEdit).
  # Requests submitted before that carry a correction type and one proposed
  # punch (legacy_punch_correction?) and keep their own rules.
  validates :correction_type, presence: true, if: :legacy_punch_correction?
  validates :proposed_time,   presence: true, if: :legacy_punch_correction?
  validates :proposed_date,   presence: true, if: :legacy_punch_correction?
  validate :punch_edit_valid, on: :create, if: :punch_correction?

  before_validation :capture_submitted_attendance, on: :create, if: :punch_correction?
  before_validation :default_proposed_date, if: :legacy_punch_correction?
  before_save :derive_affects_payroll
  # A request created without an explicit submitter was submitted by the
  # employee themselves. On-behalf creation sets the submitter explicitly
  # (Requests::Submitter); it is never taken from request params.
  before_validation :default_submitted_by, on: :create

  # Review-queue display priority: pending first, then approved, then rejected,
  # then any remaining status (e.g. paid). Drives the default index ordering so
  # managers always see actionable (pending) requests at the top.
  REVIEW_PRIORITY = %w[pending approved rejected].freeze

  # Business scoping through user, not branch.
  scope :for_business, ->(business) {
    joins(:user).where(users: { business_id: business.id })
  }

  # Default index order, computed entirely in the database: status priority
  # (pending → approved → rejected → other), then newest-first within each group.
  scope :sorted_for_review, -> {
    order(Arel.sql(review_priority_case)).order(created_at: :desc)
  }

  # Priority ordering for the UI index:
  #   1 – Pending (actionable for managers)
  #   2 – Approved salary advances awaiting disbursement (actionable for accountants)
  #   3 – Paid / other approved requests (completed)
  #   4 – Rejected
  #   5 – Everything else (cancelled, etc.)
  # Requires a LEFT JOIN on advances so we can distinguish "approved + no advance"
  # (awaiting payment) from "approved + advance exists" (already disbursed).
  scope :priority_order, -> {
    left_joins(:advance)
      .order(Arel.sql(priority_case_sql))
      .order(created_at: :desc)
  }

  def self.priority_case_sql
    <<~SQL.squish
      CASE
        WHEN employee_requests.status = 'pending' THEN 1
        WHEN employee_requests.status = 'approved'
             AND employee_requests.request_type = 'salary_advance'
             AND advances.id IS NULL THEN 2
        WHEN employee_requests.status IN ('paid', 'approved') THEN 3
        WHEN employee_requests.status = 'rejected' THEN 4
        ELSE 5
      END
    SQL
  end

  # ── Index filters (all no-op when the value is blank, so they compose freely) ──
  scope :with_status, ->(status)  { where(status: status) if status.present? }
  scope :for_user,    ->(user_id) { where(user_id: user_id) if user_id.present? }
  # Branch membership is shift-driven: an employee belongs to a branch while they
  # hold an active ShiftAssignment to it.
  scope :for_branch,  ->(branch_id) {
    where(user_id: ShiftAssignment.user_ids_for_branches([ branch_id ])) if branch_id.present?
  }
  scope :with_request_type,       ->(type) { where(request_type: type) if type.present? }
  scope :requested_on_or_after,  ->(date) { where(requested_for_date: date..) if date.present? }
  scope :requested_on_or_before, ->(date) { where(requested_for_date: ..date) if date.present? }

  # Builds the SQL CASE expression that maps each status to its review-priority
  # rank. Values come from the REVIEW_PRIORITY constant and are quoted through the
  # connection, so the fragment is safe to wrap in Arel.sql.
  def self.review_priority_case
    whens = REVIEW_PRIORITY.each_with_index.map do |status, rank|
      "WHEN #{connection.quote(status)} THEN #{rank}"
    end.join(" ")
    "CASE employee_requests.status #{whens} ELSE #{REVIEW_PRIORITY.size} END"
  end

  # Finds pending requests from employees currently assigned (active ShiftAssignment)
  # to any of the given branches. Branch membership is shift-driven.
  scope :pending_for_branch, ->(branch_ids) {
    where(status: "pending", user_id: ShiftAssignment.user_ids_for_branches(branch_ids))
      .distinct
  }

  # Returns the number of approved permission minutes for a user on a given date.
  # Zero means no exemption applies. Used by EntryCalculator for partial reduction.
  def self.approved_minutes(user:, date:, type:)
    request = where(
      user:               user,
      requested_for_date: date,
      request_type:       type,
      status:             "approved",
      affects_payroll:    true
    ).first
    request&.duration_minutes.to_i
  end

  # A punch the reviewer altered during approval: `proposed` / `proposed_date`
  # are the employee's original values (never overwritten), `approved` /
  # `approved_date` what the reviewer applied.
  ReviewerTimeChange = Struct.new(:field, :proposed, :approved, :proposed_date, :approved_date,
                                  keyword_init: true) do
    def date_changed? = approved_date != proposed_date
    def time_changed? = EmployeeRequest.normalized_clock(approved) != EmployeeRequest.normalized_clock(proposed)
  end

  # "9:05" / "09:05:00" → "09:05"; nil when blank or not a valid clock time.
  def self.normalized_valid_clock(value)
    minutes = OvernightShift.minutes(value) or return nil

    format("%02d:%02d", minutes / 60, minutes % 60)
  end

  # "15:10" / "15:10:00" → "15:10"; nil when blank.
  def self.normalized_clock(value)
    return if value.blank?

    format("%02d:%02d", *value.to_s.split(":").first(2).map(&:to_i))
  end

  # A fingerprint correction compared with the work date's record read at
  # submission (submitted_record_found is set) — every request since the
  # correction type was removed.
  def punch_edit?
    punch_correction? && !submitted_record_found.nil?
  end

  # A correction submitted with a correction type and one proposed punch.
  def legacy_punch_correction?
    punch_correction? && submitted_record_found.nil?
  end

  # The punches this request changes and to what (Requests::PunchEdit) — the
  # employee's times, or a reviewer's.
  def punch_edit(check_in_time: requested_check_in_time, check_out_time: requested_check_out_time)
    Requests::PunchEdit.for(self, check_in_time: check_in_time, check_out_time: check_out_time)
  end

  # The correction has been applied to attendance (approved; possibly cancelled
  # since): legacy — the snapshot it took; otherwise the final values it set.
  def correction_applied?
    return original_check_in_at.present? if legacy_punch_correction?

    applied_punch_changes.any?
  end

  # field => moment applied at approval (changed punches only).
  def applied_punch_changes
    { check_in: approved_check_in_at, check_out: approved_check_out_at }.compact
  end

  # The approval created the work date's attendance record.
  def created_attendance_record?
    punch_edit? && submitted_record_found == false && correction_applied?
  end

  # The employee's proposed punch date (defaults to the work date).
  def proposed_punch_date
    proposed_date || requested_for_date
  end

  # The punch the correction applies: the reviewer's final datetime
  # (approved_punch_at) when set, otherwise the employee's proposal — taken
  # literally, never day-shifted. Split into the business-timezone date and
  # "HH:MM" that PunchCorrectionApplier builds the moment from. Legacy approvals
  # (before approved_punch_at) only stored a reviewer time string.
  def final_punch_date
    approved_punch_local&.to_date || proposed_punch_date
  end

  def final_punch_time
    approved_punch_local&.strftime("%H:%M") || approved_time.presence || proposed_time
  end

  def approved_punch_local
    approved_punch_at&.in_time_zone(user.business.timezone_object)
  end

  # Which attendance punch a legacy correction targets: :check_in or :check_out.
  def correction_field
    return unless legacy_punch_correction?

    correction_missing_check_in? || correction_wrong_check_in_time? ? :check_in : :check_out
  end

  # Reviewer edits (date and/or time) derived from the persisted request values,
  # not from the resulting attendance record. Empty when the proposal was
  # approved as-is (or the request has not been approved). approved_time /
  # approved_punch_at are nil on legacy approvals that used the proposal — no change.
  def reviewer_time_changes
    return [] unless punch_correction? && reviewed_at.present?
    return punch_edit_reviewer_changes if punch_edit?

    change = ReviewerTimeChange.new(field: correction_field,
                                    proposed: proposed_time, approved: final_punch_time,
                                    proposed_date: proposed_punch_date, approved_date: final_punch_date)
    change.date_changed? || change.time_changed? ? [ change ] : []
  end

  private

  # The work date's attendance as Attendance & Payroll has it now — the
  # baseline the times are compared with, never taken from the client. Clears
  # what only legacy requests carry and normalizes the times to "HH:MM".
  def capture_submitted_attendance
    self.correction_type = nil
    self.proposed_date   = nil
    self.proposed_time   = nil
    self.requested_check_in_time  = self.class.normalized_valid_clock(requested_check_in_time) || requested_check_in_time.presence
    self.requested_check_out_time = self.class.normalized_valid_clock(requested_check_out_time) || requested_check_out_time.presence
    return unless user.present? && requested_for_date.present?

    # A date with only a soft-deleted record has no record to correct: the
    # approval creates a new active one (the deleted one stays as history).
    day = Requests::RequestFormReads.attendance_day(user: user, date: requested_for_date)
    day = nil if day&.deleted?
    self.submitted_record_found         = !day.nil?
    self.submitted_attendance_record_id = day&.record_id
    self.submitted_check_in_at          = day&.check_in_at
    self.submitted_check_out_at         = day&.check_out_at
  end

  def punch_edit_valid
    return unless user.present? && requested_for_date.present? && !submitted_record_found.nil?

    edit = punch_edit
    case edit.error
    when :equal_times       then errors.add(:requested_check_out_time, I18n.t("requests.errors.departure_equals_attendance"))
    when :no_change         then errors.add(:base, I18n.t("requests.errors.no_punch_change"))
    when :check_in_required then errors.add(:requested_check_in_time, I18n.t("requests.errors.check_in_required_for_new_record"))
    when :order             then errors.add(:base, I18n.t("requests.errors.check_out_not_after_check_in"))
    when :invalid_time
      { requested_check_in_time: requested_check_in_time, requested_check_out_time: requested_check_out_time }.each do |attr, value|
        errors.add(attr, :invalid) if value.present? && OvernightShift.minutes(value).nil?
      end
    end
  end

  # Reviewer edits of a punch-edit request: each punch whose applied value
  # differs from the one the employee's times give (including a change the
  # reviewer removed by restoring the original value).
  def punch_edit_reviewer_changes
    requested = punch_edit.changes
    applied   = applied_punch_changes
    tz        = user.business.timezone_object
    (requested.keys | applied.keys).filter_map do |field|
      next if requested[field] == applied[field]

      from = requested[field]&.in_time_zone(tz)
      to   = applied[field]&.in_time_zone(tz)
      ReviewerTimeChange.new(field: field, proposed: from&.strftime("%H:%M"), approved: to&.strftime("%H:%M"),
                             proposed_date: from&.to_date, approved_date: to&.to_date)
    end
  end

  def notes_present
    errors.add(:notes, :blank) if reason.blank?
  end

  # The value the :notes error reports (read through read_attribute_for_validation).
  def notes = reason

  # For same-day (non-overnight) corrections the punch date equals the work date,
  # so we default it to avoid forcing employees to re-enter it. Overnight shifts
  # (e.g. a check-out after midnight) must set proposed_date explicitly.
  def default_proposed_date
    self.proposed_date ||= requested_for_date
  end

  def default_submitted_by
    self.submitted_by ||= user
  end

  # affects_payroll drives EntryCalculator exemptions; only duration-based types apply.
  def derive_affects_payroll
    self.affects_payroll = late_permission? || early_leave?
  end

  def within_advance_limit
    return unless amount.present? && user.present?

    result = Requests::RequestFormReads.advance_limit(user: user)
    return unless result  # no limit configured — unrestricted

    return unless result.no_profile? || amount.to_f > result.available

    # The limit is derived from the employee's salary. Only the employee is told
    # why (no salary profile / the remaining amount); someone submitting on their
    # behalf gets one message for both, so it reveals neither the amount nor
    # whether a salary profile exists (SEC-M2-5).
    if submitted_by_id.present? && submitted_by_id != user_id
      errors.add(:amount, I18n.t("requests.errors.exceeds_advance_limit_on_behalf"))
    elsif result.no_profile?
      errors.add(:amount, I18n.t("requests.errors.no_salary_profile"))
    else
      errors.add(:amount,
                 I18n.t("requests.errors.exceeds_advance_limit",
                        available: result.available,
                        currency:  user.business.currency))
    end
  end

  def shift_supports_request_type
    return unless user.present? && requested_for_date.present?

    assignment = ShiftAssignment.active_on(requested_for_date).find_by(user: user)
    return unless assignment&.shift&.hour_based?

    errors.add(:request_type, I18n.t("requests.errors.unavailable_for_hour_based"))
  end

  def within_monthly_permission_limit
    return unless duration_minutes.present? && requested_for_date.present? && user.present?

    limit = permission_limit
    return unless limit.present?

    month_start = requested_for_date.beginning_of_month
    month_end   = requested_for_date.end_of_month

    used = self.class
               .where(user: user, request_type: request_type, status: %w[pending approved])
               .where(requested_for_date: month_start..month_end)
               .sum(:duration_minutes)

    remaining = [ limit - used, 0 ].max
    if duration_minutes > remaining
      errors.add(:duration_minutes,
                 I18n.t("requests.errors.exceeds_monthly_limit",
                        remaining: remaining, limit: limit))
    end
  end

  # Reads the monthly permission limit from the employee's active shift on the
  # requested date. Falls back to the business-level setting for shifts that
  # predate the per-shift configuration (i.e. still have nil values).
  def permission_limit
    shift = ShiftAssignment.active_on(requested_for_date).find_by(user: user)&.shift
    if late_permission?
      shift&.max_late_permission_minutes || user.business.max_late_permission_minutes
    elsif early_leave?
      shift&.max_early_leave_permission_minutes || user.business.max_early_leave_permission_minutes
    end
  end
end
