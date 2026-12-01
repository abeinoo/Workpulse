module Requests
  # Workforce contract for the attendance and payroll side of a punch-correction
  # request (Pilot 10 — Punch Correction, M2; module-boundaries.md §12.1 / §14.2
  # #3 and the punch half of #4).
  #
  # The request, its lifecycle (approve, reject, cancel), the reviewer's chosen
  # moment, the snapshot persisted on the request and the request audit are
  # Workforce's. The attendance record, its recomputation, the attendance
  # window, duration checks, penalty lines, payroll periods and entries belong
  # to Attendance & Payroll, which sits downstream of Workforce, so Workforce
  # must not name them. Workforce defines WHAT it needs; Attendance & Payroll
  # implements it and registers the implementation at boot
  # (config/initializers/request_punch_correction_effects.rb). This module has
  # no dependency on Attendance & Payroll.
  #
  # Calls are synchronous and in-process — no event bus, job or HTTP.
  # correction_approved / correction_cancelled run inside the caller's
  # transaction (the approve / cancel transaction); correction_facts reads only.
  # An unexpected handler error propagates; the caller decides how to report it.
  #
  # Arguments the caller computes (request data, so they stay in Workforce):
  #   changes      — the punches to set: a Hash of :check_in / :check_out (one or
  #                  both) => the corrected moment in the business timezone. A
  #                  legacy request (one correction type) sets exactly one.
  #                  correction_facts accepts a nil moment (an unparseable
  #                  proposal), the write operations do not.
  #   expected     — what Workforce read when the request was submitted (an
  #                  Expectation), or nil for a legacy request (no check). The
  #                  record must still be exactly that: the same record with the
  #                  same punches, or still no record.
  #   baseline / snapshot — the punches before the correction (Snapshot), as
  #                  persisted on the request when it was applied
  #   fields       — the punches an applied correction set (cancellation)
  #   created      — the applied correction created the attendance record
  #   record_id    — the exact record an applied correction changed or created
  #                  (cancellation; nil for a legacy request: the work date's
  #                  active record)
  #
  # Records are the work date's ACTIVE record (deleted_at nil); a soft-deleted
  # one is history — never corrected, restored or reused.
  #
  # A handler must respond to:
  #   correction_facts(request:, changes:, baseline:)
  #     — read-only facts about the correction against the employee's attendance
  #       for the request's date: a Facts. baseline nil → judged against the
  #       live attendance record; a Snapshot → against the punches before an
  #       already-applied correction. Never writes anything.
  #   correction_approved(request:, changes:, expected:, actor:)
  #     — the request is being approved: apply the changed punches to the
  #       attendance record (or, when expected says there was no record, create
  #       it — it needs a check-in) and bring the payroll it owns in line. An
  #       Approval: status :applied with the Snapshot of the punches it replaced
  #       (all nil for a created record), whether it created the record, and the
  #       resulting worked minutes / duration severity; or one of the REFUSALS
  #       (nothing written). It never writes the request, its status, its final
  #       values, its snapshot or the audit — Workforce persists those.
  #   correction_cancelled(request:, fields:, snapshot:, created:, record_id:, actor:)
  #     — the approved correction is being cancelled: restore the given punches
  #       of that record from the snapshot (or remove the record the correction
  #       created) and the payroll it owns — never another record of the date,
  #       never a deleted one. One of CANCEL_RESULTS (a Symbol): :reverted, or a
  #       refusal (nothing written).
  #
  # actor — the reviewer / canceller (a User) the effect is performed for.
  #
  # Concurrency (Pilot 10 M4-2): the caller has already locked the request row
  # (Workforce); the handler locks the payroll period row and the attendance
  # record it checks and writes under — lock order request → payroll period →
  # attendance record → payroll rows — so neither can change between its check
  # and the write. A record created concurrently is caught by the unique
  # (user, work date) index and refused, never duplicated.
  module PunchCorrectionEffects
    OPERATIONS = %i[correction_facts correction_approved correction_cancelled].freeze

    FIELDS = %i[check_in check_out].freeze

    # Approval refusals: the payroll period of the request's month is finalized /
    # paid; there is no attendance record for the date (legacy requests); the
    # corrected punches would be out of order (a check-out not strictly after
    # the check-in, or a check-out before the check-in); the attendance record
    # is not what was submitted against (changed, created or removed since —
    # attendance_changed), or was deleted (attendance_record_deleted); a record
    # to create has no check-in (check_in_required).
    REFUSALS = %i[
      payroll_locked no_attendance_record check_out_not_after_check_in check_out_before_check_in
      attendance_changed attendance_record_deleted check_in_required
    ].freeze

    CANCEL_RESULTS = %i[reverted payroll_locked no_attendance_record].freeze

    # The punches before a correction (persisted by Workforce on the request).
    Snapshot = Struct.new(:check_in_at, :check_out_at, :check_in_source, :check_out_source, keyword_init: true)

    # The attendance record as Workforce read it at submission: whether there was
    # one, its id and punches.
    Expectation = Struct.new(:record_found, :record_id, :check_in_at, :check_out_at, keyword_init: true) do
      def record_found? = record_found
    end

    # Read-only attendance facts for a correction.
    #   record_found             — an ACTIVE attendance record exists for the date
    #   record_id                — that record
    #   check_in_at / _out_at    — its punches (or the baseline's)
    #   record_deleted           — a soft-deleted record exists for the date (history)
    #   inside_window            — every changed punch falls inside the expected attendance window
    #   outside_fields           — the changed punches that do not
    #   shift_name               — the shift assigned on that date (nil without one)
    #   shift_required_hours     — its required hours (hour-based shifts; nil otherwise / without one)
    #   shift_starts_at / _ends_at — the scheduled shift on that date (nil without a fixed-time shift)
    #   projected_worked_minutes — worked minutes the record would have with the correction (nil if a punch is missing)
    #   duration_severity        — nil, :suspicious or :critical for the projected minutes
    Facts = Struct.new(:record_found, :record_id, :record_deleted, :check_in_at, :check_out_at, :inside_window, :outside_fields,
                       :shift_name, :shift_required_hours, :shift_starts_at, :shift_ends_at,
                       :projected_worked_minutes, :duration_severity,
                       keyword_init: true) do
      def record_found? = record_found
      def inside_window? = inside_window
    end

    # The outcome of correction_approved. created / record_id: whether the
    # correction created the attendance record, and the record it applied to.
    Approval = Struct.new(:status, :snapshot, :created, :record_id, :worked_minutes, :duration_severity,
                          keyword_init: true) do
      def applied? = status == :applied
      def refused? = !applied?
    end

    # Raised when an operation is requested before any handler is registered —
    # an attendance / payroll effect is never silently skipped.
    class NotRegistered < StandardError; end

    class << self
      def register(handler)
        missing = OPERATIONS.reject { |operation| handler.respond_to?(operation) }
        raise ArgumentError, "#{handler} does not implement #{missing.join(', ')}" if missing.any?

        @handler = handler
      end

      def handler
        @handler || raise(NotRegistered, "No Requests::PunchCorrectionEffects handler is registered")
      end

      def correction_facts(request:, changes:, baseline: nil)
        check_changes!(changes, allow_nil_moments: true)
        check_snapshot!(baseline, allow_nil: true)

        facts = handler.correction_facts(request: request, changes: changes, baseline: baseline)
        return facts if facts.is_a?(Facts)

        raise ArgumentError, "#{handler}.correction_facts returned #{facts.class}, expected #{Facts}"
      end

      def correction_approved(request:, changes:, expected:, actor:)
        check_changes!(changes)
        check_expectation!(expected)
        check_actor!(actor)

        approval = handler.correction_approved(request: request, changes: changes, expected: expected, actor: actor)
        check_approval!(approval)
        approval
      end

      def correction_cancelled(request:, fields:, snapshot:, created:, actor:, record_id: nil)
        check_fields!(fields)
        check_snapshot!(snapshot)
        check_actor!(actor)

        result = handler.correction_cancelled(request: request, fields: fields, snapshot: snapshot,
                                              created: created == true, record_id: record_id, actor: actor)
        return result if CANCEL_RESULTS.include?(result)

        raise ArgumentError, "#{handler}.correction_cancelled returned #{result.inspect}, expected one of #{CANCEL_RESULTS.inspect}"
      end

      private

      def check_fields!(fields)
        unless fields.is_a?(Array) && fields.any? && (fields - FIELDS).empty? && fields.uniq == fields
          raise ArgumentError, "fields must be a non-empty list of #{FIELDS.inspect}, got #{fields.inspect}"
        end
      end

      def check_changes!(changes, allow_nil_moments: false)
        raise ArgumentError, "changes must be a Hash, got #{changes.class}" unless changes.is_a?(Hash)

        check_fields!(changes.keys)
        changes.each do |field, moment|
          next if moment.nil? && allow_nil_moments
          raise ArgumentError, "the #{field} change must be a time, got #{moment.inspect}" unless moment.respond_to?(:to_time) && !moment.is_a?(String)
        end
      end

      def check_expectation!(expected)
        return if expected.nil? || expected.is_a?(Expectation)

        raise ArgumentError, "expected must be nil or a #{Expectation}, got #{expected.class}"
      end

      def check_actor!(actor)
        raise ArgumentError, "actor must be a User, got #{actor.class}" unless actor.is_a?(::User)
      end

      def check_snapshot!(snapshot, allow_nil: false)
        return if snapshot.nil? && allow_nil
        raise ArgumentError, "expected a #{Snapshot}, got #{snapshot.class}" unless snapshot.is_a?(Snapshot)
      end

      def check_approval!(approval)
        raise ArgumentError, "expected a #{Approval}, got #{approval.class}" unless approval.is_a?(Approval)

        if approval.applied?
          raise ArgumentError, "an applied Approval needs a #{Snapshot}" unless approval.snapshot.is_a?(Snapshot)
        elsif !REFUSALS.include?(approval.status)
          raise ArgumentError, "unknown Approval status #{approval.status.inspect}, expected :applied or one of #{REFUSALS.inspect}"
        end
      end
    end
  end
end
