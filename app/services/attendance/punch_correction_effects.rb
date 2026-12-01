module Attendance
  # Attendance & Payroll implementation of the Workforce
  # Requests::PunchCorrectionEffects contract (registered in
  # config/initializers/request_punch_correction_effects.rb):
  #
  #   correction_facts     → the attendance window (Attendance::PunchWindow) for
  #                          every changed punch, the record's projected
  #                          recomputation (RecordRecomputer on an unsaved copy,
  #                          or on an unsaved new record) and
  #                          Attendance::DurationCheck; read by
  #                          Requests::PunchCorrectionAssessment
  #   correction_approved  → the punch writes and recomputation — or the
  #                          creation of the work date's record through
  #                          Attendance::ManualEntryService.build_record_at —
  #                          then the entry's full recalculation (M4-3)
  #   correction_cancelled → the restore of the changed punches from the
  #                          snapshot — or the removal (Attendance::RecordDeleter,
  #                          a soft delete) of the record the correction created —
  #                          then the entry's full recalculation
  #
  # Both write operations run inside the caller's transaction, after Workforce
  # has locked the request row. They lock the payroll period of the request's
  # month and then the attendance record (FOR UPDATE) — the "period first" order
  # of Attendance::PunchService, Payroll::Approver and
  # Payroll::OvertimeRecalculator — before checking them, so neither can change
  # between the check and the write. Every refusal is decided before anything
  # is written.
  #
  # Calls nothing in Workforce.
  module PunchCorrectionEffects
    module_function

    def correction_facts(request:, changes:, baseline: nil)
      contract = Requests::PunchCorrectionEffects
      window   = Attendance::PunchWindow.for(user: request.user, work_date: request.requested_for_date)
      record   = AttendanceRecord.active.find_by(user: request.user, work_date: request.requested_for_date)

      check_in_at  = baseline ? baseline.check_in_at  : record&.check_in_at
      check_out_at = baseline ? baseline.check_out_at : record&.check_out_at
      projected    = projected_worked_minutes(request, record, changes, check_in_at, check_out_at)
      outside      = changes.filter_map { |field, moment| field unless window.cover?(moment) }

      contract::Facts.new(
        record_found:             !record.nil?, # not present? — the status enum defines it
        record_id:                record&.id,
        record_deleted:           AttendanceRecord.deleted.exists?(user: request.user, work_date: request.requested_for_date),
        check_in_at:              check_in_at,
        check_out_at:             check_out_at,
        inside_window:            outside.empty?,
        outside_fields:           outside,
        shift_name:               window.shift&.name,
        shift_required_hours:     window.shift&.required_hours,
        shift_starts_at:          window.shift_starts_at,
        shift_ends_at:            window.shift_ends_at,
        projected_worked_minutes: projected,
        duration_severity:        Attendance::DurationCheck.severity(projected, business: request.user.business)
      )
    end

    # Refusals, in order: the record is not what the request was submitted
    # against (expected) — or, for a legacy request, there is no record; the
    # request month's payroll period finalized / paid; a record to create
    # without a check-in; the corrected punches out of order.
    def correction_approved(request:, changes:, expected:, actor:)
      contract = Requests::PunchCorrectionEffects
      period   = locked_period_for(request)
      # The exact record the request was submitted against, else (none then, or
      # a legacy request) the work date's active record.
      record   = expected&.record_found? ? record_by_id(expected.record_id) : record_for(request, lock: true)

      refusal = expectation_refusal(record, expected)
      return contract::Approval.new(status: refusal) if refusal
      return contract::Approval.new(status: :payroll_locked) if period&.locked?

      return create_record(request, changes, period, actor) if record.nil?

      check_in_at  = changes.fetch(:check_in,  record.check_in_at)
      check_out_at = changes.fetch(:check_out, record.check_out_at)
      order = order_refusal(changes, check_in_at, check_out_at)
      return contract::Approval.new(status: order) if order

      snapshot = contract::Snapshot.new(
        check_in_at:      record.check_in_at,
        check_out_at:     record.check_out_at,
        check_in_source:  record.check_in_source,
        check_out_source: record.check_out_source
      )

      # Only the changed punches are written; the other keeps its value and source.
      changes.each do |field, moment|
        record.public_send(:"#{field}_at=", moment)
        record.public_send(:"#{field}_source=", "admin_manual")
      end
      record.save!
      Attendance::RecordRecomputer.recompute!(record)
      record.save!

      recalculate_payroll(request, period, actor)

      contract::Approval.new(status: :applied, snapshot: snapshot, created: false, record_id: record.id,
                             worked_minutes: record.worked_minutes, duration_severity: record.duration_severity)
    end

    # Refusals, in order: no (live) attendance record; the request month's
    # payroll period finalized / paid. A RecordInvalid while restoring
    # propagates (the caller maps it); any other error propagates and rolls the
    # cancellation back.
    def correction_cancelled(request:, fields:, snapshot:, created:, record_id:, actor:)
      period = locked_period_for(request)
      # The exact record the correction changed or created; a legacy request
      # (no id) — the work date's active record. Never a deleted one.
      record = record_id ? record_by_id(record_id) : record_for(request, lock: true)
      return :no_attendance_record if record.nil? || record.deleted?
      return :payroll_locked if period&.locked?

      if created
        # The record exists only because of this correction: soft-deleted
        # (audited) through the standard deletion — never destroyed.
        result = Attendance::RecordDeleter.call(record: record, deleted_by: actor,
                                                reason: I18n.t("requests.punch_effects.created_record_removed"))
        raise ActiveRecord::RecordInvalid, record unless result.success?
      else
        fields.each do |field|
          record.public_send(:"#{field}_at=", snapshot.public_send(:"#{field}_at"))
          record.public_send(:"#{field}_source=", snapshot.public_send(:"#{field}_source"))
        end
        record.save!
        Attendance::RecordRecomputer.recompute!(record)
        record.save!
      end

      recalculate_payroll(request, period, actor)

      :reverted
    end

    # A record that is not the one the request was submitted against: that
    # record deleted, gone or with changed punches; an active record created
    # since (when there was none). nil when it is still exactly that one (or, for
    # a legacy request, when the date has an active record).
    def expectation_refusal(record, expected)
      return (record ? nil : :no_attendance_record) if expected.nil?
      return (record ? :attendance_changed : nil) unless expected.record_found?
      return :attendance_changed if record.nil?
      return :attendance_record_deleted if record.deleted?

      unchanged = record.check_in_at == expected.check_in_at && record.check_out_at == expected.check_out_at
      unchanged ? nil : :attendance_changed
    end

    # The corrected punches must be in order: a changed check-out strictly
    # after the check-in, and never a check-out before the check-in (the rules
    # legacy corrections have always had; a punch edit's own rules —
    # Requests::PunchEdit — refuse an equal pair earlier). Dates are applied
    # exactly as given — never moved to another day.
    def order_refusal(changes, check_in_at, check_out_at)
      return unless check_in_at && check_out_at
      return :check_out_not_after_check_in if changes.key?(:check_out) && check_out_at <= check_in_at

      :check_out_before_check_in if check_out_at < check_in_at
    end

    # The work date had no record when the request was submitted, and still has
    # none: create it with the standard manual-entry builder. The unique
    # (user, work date) index catches one created concurrently (the savepoint
    # keeps the caller's transaction usable) — refused, never duplicated.
    def create_record(request, changes, period, actor)
      contract = Requests::PunchCorrectionEffects
      return contract::Approval.new(status: :check_in_required) unless changes[:check_in]

      order = order_refusal(changes, changes[:check_in], changes[:check_out])
      return contract::Approval.new(status: order) if order

      record = Attendance::ManualEntryService.build_record_at(
        employee: request.user, actor: actor, work_date: request.requested_for_date,
        check_in_at: changes[:check_in], check_out_at: changes[:check_out]
      )
      begin
        AttendanceRecord.transaction(requires_new: true) { record.save! }
      rescue ActiveRecord::RecordNotUnique
        return contract::Approval.new(status: :attendance_changed)
      rescue ActiveRecord::RecordInvalid
        # The model's own uniqueness check saw the concurrent record first.
        raise unless record.errors.of_kind?(:work_date, :taken)

        return contract::Approval.new(status: :attendance_changed)
      end
      record.attendance_adjustments.create!(
        adjusted_by: actor,
        field_name:  "punch_correction_create",
        old_value:   nil,
        new_value:   "in=#{record.check_in_at.iso8601} out=#{record.check_out_at&.iso8601 || '—'}",
        reason:      I18n.t("requests.punch_effects.created_record_reason")
      )

      recalculate_payroll(request, period, actor)

      contract::Approval.new(status: :applied, snapshot: contract::Snapshot.new, created: true, record_id: record.id,
                             worked_minutes: record.worked_minutes, duration_severity: record.duration_severity)
    end

    # Decisions A / B / C (Pilot 10 M4-3): the employee's entry in the (locked,
    # open) period is re-derived from attendance by Payroll::EntryRecalculator, as
    # every other attendance mutation does — penalty lines created / updated /
    # removed (A), approved permission minutes applied (B), worked days, overtime
    # and absences re-derived, management decisions (overtime override, waivers,
    # addition cancellations) re-applied (C). Inside the caller's transaction;
    # any error propagates and rolls the approval / cancellation back.
    #
    # Only an EXISTING entry is recalculated (EntryCalculator would create one):
    # a punch correction never creates a payroll entry. The entry row is locked
    # after the period and record rows (lock order request → period → record →
    # entry, as Payroll::OvertimeRecalculator).
    def recalculate_payroll(request, period, actor)
      return unless period

      entry = PayrollEntry.lock.find_by(payroll_period: period, user: request.user)
      return unless entry

      result = Payroll::EntryRecalculator.call(user: request.user, period: period, triggered_by: actor)
      # A real error (not ActiveRecord::Rollback, which a joined transaction
      # block would swallow): the caller's whole transaction must roll back.
      raise RecalculationFailed, result.error.to_s unless result.ok?
    end

    class RecalculationFailed < StandardError; end

    # The work date's ACTIVE record (one at most: the partial unique index);
    # lock: row-locked until the caller's transaction ends.
    def record_for(request, lock: false)
      scope = record_scope.active
      scope = scope.lock if lock
      scope.find_by(user: request.user, work_date: request.requested_for_date)
    end

    # One record by id — deleted or not (the caller decides) — row-locked.
    def record_by_id(id)
      record_scope.lock.find_by(id: id)
    end

    def record_scope
      AttendanceRecord.includes(shift_assignment: [ :rule_profile, { shift: :penalty_rules } ])
    end

    # The payroll period of the request's month (any status), row-locked until
    # the caller's transaction ends; nil when there is none.
    def locked_period_for(request)
      PayrollPeriod.lock.find_by(
        business:     request.user.business,
        period_month: request.requested_for_date.month,
        period_year:  request.requested_for_date.year
      )
    end

    # Worked minutes the record would have with the changes, recomputed on an
    # unsaved copy (or an unsaved new record when there is none) so nothing is
    # persisted; nil without a moment or the other punch.
    def projected_worked_minutes(request, record, changes, check_in_at, check_out_at)
      return if changes.empty? || changes.values.any?(&:nil?)

      copy = record ? record.dup : Attendance::ManualEntryService.build_record_at(
        employee: request.user, actor: nil, work_date: request.requested_for_date,
        check_in_at: changes[:check_in] || check_in_at, check_out_at: changes[:check_out] || check_out_at
      )
      copy.check_in_at  = changes.fetch(:check_in, check_in_at)
      copy.check_out_at = changes.fetch(:check_out, check_out_at)
      return unless copy.check_in_at

      Attendance::RecordRecomputer.recompute!(copy)
      copy.worked_minutes
    end
  end
end
