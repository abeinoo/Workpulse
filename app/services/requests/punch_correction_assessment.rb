module Requests
  # Read-only check of a punch correction against the employee's expected
  # attendance window and the worked duration it would produce. Never mutates
  # anything. The attendance facts come from Attendance & Payroll through the
  # Workforce contract Requests::PunchCorrectionEffects.correction_facts
  # (Pilot 10 M3); this class names nothing from Attendance & Payroll.
  #
  # The judged moments are the ones the approval would actually write — the
  # changes:
  #   * a legacy request (one correction type): its one punch, at the final
  #     date + time exactly as selected (no automatic day shifting);
  #   * a punch edit: the punches Requests::PunchEdit finds changed — for the
  #     employee's times, a reviewer's times (check_in_time / check_out_time),
  #     or, once applied, the values the approval set.
  #
  # Used by the request form (employee warning), the detail page (reviewer
  # warning) and Requests::Approver (server-side confirmation gate).
  class PunchCorrectionAssessment
    # The attendance window as the views read it: plain values, no Attendance &
    # Payroll objects. shift is nil without an assigned shift.
    Window = Struct.new(:work_date, :shift, :shift_starts_at, :shift_ends_at, keyword_init: true)
    Shift  = Struct.new(:name, :required_hours, keyword_init: true)

    attr_reader :request, :date, :time_str, :effective_at, :edit, :changes

    # date / time_str: a legacy request's punch to judge (the reviewer's
    # selection; default the request's final punch). check_in_time /
    # check_out_time: a punch edit's times to judge (a reviewer's; default the
    # employee's).
    def self.for(request, date: nil, time_str: nil, check_in_time: nil, check_out_time: nil)
      new(request, date: date, time_str: time_str, check_in_time: check_in_time, check_out_time: check_out_time)
    end

    def initialize(request, date: nil, time_str: nil, check_in_time: nil, check_out_time: nil)
      @request = request
      if request.punch_edit?
        @edit = request.punch_edit(check_in_time: check_in_time.presence || request.requested_check_in_time,
                                   check_out_time: check_out_time.presence || request.requested_check_out_time)
        @changes = applied? ? request.applied_punch_changes : @edit.changes
      else
        @date     = date || request.final_punch_date
        @time_str = time_str.presence || request.final_punch_time
        @effective_at = if legacy_approval?
          PunchCorrectionApplier.legacy_applied_punch_at(
            request: request, check_in_at: original_check_in_at, check_out_at: original_check_out_at
          )
        else
          PunchCorrectionApplier.effective_punch_at(request: request, date: @date, time_str: @time_str)
        end
        @changes = { request.correction_field => @effective_at }
      end
    end

    def inside_window?
      facts.inside_window?
    end

    # The changed punches outside the window (punch edits list each one).
    def outside_fields
      facts.outside_fields
    end

    def window
      @window ||= Window.new(
        work_date:       request.requested_for_date,
        shift:           facts.shift_name && Shift.new(name: facts.shift_name, required_hours: facts.shift_required_hours),
        shift_starts_at: facts.shift_starts_at,
        shift_ends_at:   facts.shift_ends_at
      )
    end

    # The judged punches differ from the employee's (a reviewer changed them).
    def reviewer_modified?
      return changes != request.punch_edit.changes if request.punch_edit?

      date != request.proposed_punch_date ||
        EmployeeRequest.normalized_clock(time_str) != EmployeeRequest.normalized_clock(request.proposed_time)
    end

    # Punches before this correction: the snapshot taken at approval once the
    # correction has been applied, otherwise the live attendance record.
    def original_check_in_at
      applied? ? request.original_check_in_at : facts.check_in_at
    end

    def original_check_out_at
      applied? ? request.original_check_out_at : facts.check_out_at
    end

    # The punch after the correction: changed, else the original.
    def final_at(field)
      changes.fetch(field) { field == :check_in ? original_check_in_at : original_check_out_at }
    end

    # Worked minutes the record would have with this correction applied,
    # recomputed by Attendance & Payroll on an unsaved copy; nil when a punch
    # is missing.
    def projected_worked_minutes
      facts.projected_worked_minutes
    end

    # The corrected punches would put the check-out before (or, for a changed
    # punch, at) the check-in. Never auto-fixed by moving the date: approval is
    # refused until the punches are in order.
    def punch_order_invalid?
      return true if check_out_not_after_check_in?
      return false unless facts.record_found? || request.punch_edit?

      check_in_at  = final_at(:check_in)
      check_out_at = final_at(:check_out)
      return false unless check_in_at && check_out_at

      check_out_at < check_in_at
    end

    # A changed punch puts the check-out at or before the check-in. Compares
    # full datetimes, so an overnight check-out dated the next day (19:00 →
    # 02:00) is valid. Legacy: check-out corrections only.
    def check_out_not_after_check_in?
      return false if request.punch_edit? && changes.empty?
      return false if !request.punch_edit? && !changes.key?(:check_out)

      check_in_at  = final_at(:check_in)
      check_out_at = final_at(:check_out)
      return false unless check_in_at && check_out_at

      check_out_at <= check_in_at
    end

    # The message for an invalid punch order (see punch_order_invalid?).
    def punch_order_error
      key = check_out_not_after_check_in? ? "check_out_not_after_check_in" : "check_out_before_check_in"
      I18n.t("requests.errors.#{key}")
    end

    def duration_severity
      facts.duration_severity
    end

    # Approval needs an explicit reviewer confirmation when a punch is outside
    # the window or the result is an abnormal worked duration.
    def requires_confirmation?
      !inside_window? || duration_severity.present?
    end

    # The live record is no longer the one the punch edit was submitted against
    # (approval will be refused until the request is reassessed).
    def attendance_changed_since_submission?
      return false unless request.punch_edit? && !applied?

      if request.submitted_record_found
        !facts.record_found? || facts.record_id != request.submitted_attendance_record_id ||
          facts.check_in_at != request.submitted_check_in_at || facts.check_out_at != request.submitted_check_out_at
      else
        facts.record_found?
      end
    end

    # The record the request was submitted against has been deleted since (and
    # the date has no active record).
    def submitted_record_deleted?
      request.punch_edit? && !applied? && request.submitted_record_found == true &&
        !facts.record_found? && facts.record_deleted == true
    end

    # The work date has a soft-deleted attendance record (kept for the audit
    # trail; never corrected or reused) — shown to the reviewer.
    def deleted_record_exists?
      facts.record_deleted == true
    end

    def audit_metadata
      base = {
        inside_window:            inside_window?,
        projected_worked_minutes: projected_worked_minutes,
        duration_severity:        duration_severity
      }
      if request.punch_edit?
        base.merge(final_check_in_at: changes[:check_in]&.iso8601, final_check_out_at: changes[:check_out]&.iso8601,
                   outside_fields: outside_fields.map(&:to_s))
      else
        { final_punch_date: date&.iso8601, final_punch_time: time_str, effective_at: effective_at&.iso8601 }.merge(base)
      end
    end

    private

    # One contract call per assessment, after the changes are known (a legacy
    # approval's effective_at needs only the request's snapshot).
    def facts
      @facts ||= PunchCorrectionEffects.correction_facts(request: request, changes: facts_changes, baseline: baseline)
    end

    # A punch edit whose times change nothing is still judged (window facts of
    # the record) — on its unchanged punches; the contract needs at least one.
    def facts_changes
      return changes if changes.any?

      { check_in: edit&.final_at(:check_in) }
    end

    # The punches before an applied correction, as persisted on the request.
    def baseline
      return unless applied?

      PunchCorrectionEffects::Snapshot.new(
        check_in_at:      request.original_check_in_at,
        check_out_at:     request.original_check_out_at,
        check_in_source:  request.original_check_in_source,
        check_out_source: request.original_check_out_source
      )
    end

    def applied?
      request.correction_applied?
    end

    # Applied before reviewer-selected dates existed (see
    # PunchCorrectionApplier.legacy_applied_punch_at) — shown as it was written.
    def legacy_approval?
      !request.punch_edit? && applied? && request.approved_punch_at.nil?
    end
  end
end
