module Requests
  # Transitions an EmployeeRequest through its lifecycle.
  #
  # approve — pending → approved (all request types).
  #           For salary advances this records manager approval only; no Advance
  #           is created until an accountant/admin calls pay.
  # reject  — pending → rejected
  # pay     — approved → paid (salary advances only).
  #           Records the Advance — through the Workforce contract
  #           Requests::AdvanceEffects, implemented by Attendance & Payroll — so
  #           the amount is deducted in the next payroll generation run.
  class Approver
    include AuditLoggable
    Result = Struct.new(:success, :request, :error, keyword_init: true) do
      def success? = success
    end

    NOT_PAYABLE = "Only approved salary advance requests can be marked as paid".freeze

    # confirm_out_of_window — the reviewer explicitly acknowledged that a punch
    # correction falls outside the expected attendance window or produces an
    # abnormal worked duration. Required (server-side) for such corrections.
    # approved_at — the reviewer's final punch for a punch correction as ONE
    # datetime ("YYYY-MM-DDTHH:MM" from a datetime-local input, or a Time).
    # approved_time — shorthand used when only a time is given: that time on
    # the proposed date. Blank → the employee's proposal.
    # approved_check_in_time / approved_check_out_time — a punch edit's final
    # attendance / departure times ("HH:MM") as the reviewer left them; blank →
    # the employee's. The work date never changes and the dates follow the
    # overnight rule (Requests::PunchEdit); a time set back to the record's
    # original value is no longer a correction.
    def self.approve(request:, reviewed_by:, response_note: nil, approved_time: nil,
                     approved_at: nil, confirm_out_of_window: false,
                     approved_check_in_time: nil, approved_check_out_time: nil)
      new(request: request, reviewed_by: reviewed_by, response_note: response_note,
          approved_time: approved_time, approved_at: approved_at,
          confirm_out_of_window: confirm_out_of_window,
          approved_check_in_time: approved_check_in_time, approved_check_out_time: approved_check_out_time).approve
    end

    DATETIME_LOCAL = /\A(\d{4}-\d{2}-\d{2})[T ](\d{2}):(\d{2})/

    # A reviewer datetime ("YYYY-MM-DDTHH:MM" from a datetime-local input, or a
    # Time) as [business-timezone date, "HH:MM"] — the parts
    # PunchCorrectionApplier builds the moment from. nil when blank, :invalid
    # when unparseable.
    def self.parse_approved_at(value, business:)
      return nil if value.blank?

      unless value.is_a?(String)
        local = value.in_time_zone(business.timezone_object)
        return [ local.to_date, local.strftime("%H:%M") ]
      end

      match = value.strip.match(DATETIME_LOCAL) or return :invalid
      hours, minutes = match[2].to_i, match[3].to_i
      return :invalid if hours > 23 || minutes > 59

      [ Date.iso8601(match[1]), format("%02d:%02d", hours, minutes) ]
    rescue ArgumentError
      :invalid
    end

    def self.reject(request:, reviewed_by:, response_note: nil)
      new(request: request, reviewed_by: reviewed_by, response_note: response_note).reject
    end

    # paid_at — disbursement timestamp recorded on the Advance (defaults to now).
    # note    — optional disbursement note stored on the request.
    def self.pay(request:, paid_by:, paid_at: nil, note: nil)
      new(request: request, reviewed_by: paid_by, response_note: note, paid_at: paid_at).pay
    end

    def initialize(request:, reviewed_by:, response_note: nil, approved_time: nil, paid_at: nil,
                   approved_at: nil, confirm_out_of_window: false,
                   approved_check_in_time: nil, approved_check_out_time: nil)
      @approved_check_in_time  = approved_check_in_time
      @approved_check_out_time = approved_check_out_time
      @confirm_out_of_window = ActiveModel::Type::Boolean.new.cast(confirm_out_of_window) || false
      @approved_at   = approved_at
      @request       = request
      @reviewed_by   = reviewed_by
      @response_note = response_note
      @approved_time = approved_time
      @paid_at       = paid_at
    end

    def approve
      return err("Request is already #{@request.status}") unless @request.pending?
      return err(Approvals::SelfApproval.error_message) if self_approval?

      return approve_punch_edit if @request.punch_edit?

      @request.punch_correction? ? approve_punch_correction : approve_standard
    end

    def reject
      return err("Request is already #{@request.status}") unless @request.pending?
      return err(Approvals::SelfApproval.error_message) if self_approval?

      state_error = nil

      ActiveRecord::Base.transaction do
        # Request row first, then re-check on the committed state (F-A7): an
        # approval, rejection or cancellation committed since this copy was
        # loaded wins instead of being overwritten.
        state_error = locked_state_error
        raise ActiveRecord::Rollback if state_error

        @request.update!(
          status:        "rejected",
          reviewed_by:   @reviewed_by,
          reviewed_at:   Time.current,
          response_note: @response_note
        )

        log_audit(
          actor:     @reviewed_by,
          auditable: @request,
          action:    "reject",
          changes:   { status: ["pending", "rejected"] },
          metadata:  { request_type: @request.request_type, response_note: @response_note }
        )
      end

      return err(state_error) if state_error

      Result.new(success: true, request: @request)
    rescue ActiveRecord::RecordInvalid => e
      err(e.record.errors.full_messages.join(", "))
    end

    def pay
      return err(NOT_PAYABLE) unless payable?

      paid_at = @paid_at || Time.current
      refused = false
      blocked = nil

      ActiveRecord::Base.transaction do
        # Lock the request row and re-check on the committed state (F-A1): a
        # cancellation or payment committed since this copy was loaded wins, so a
        # stale copy can neither pay a cancelled request nor pay twice. lock!
        # reloads the row and resets the cached advance association.
        @request.lock!
        unless payable?
          refused = true
          raise ActiveRecord::Rollback
        end
        # Before any write: may this employee be paid an advance at all (not
        # while their salary payment is on hold)? Attendance & Payroll decides.
        blocked = Requests::AdvanceEffects.advance_payment_refusal(request: @request)
        raise ActiveRecord::Rollback if blocked

        update_attrs = { status: "paid", reviewed_by: @reviewed_by, reviewed_at: Time.current }
        update_attrs[:response_note] = @response_note if @response_note.present?
        @request.update!(update_attrs)
        # The Advance (Attendance & Payroll), through the Workforce contract, in
        # this transaction (Batch A).
        Requests::AdvanceEffects.advance_paid(request: @request, paid_at: paid_at)
        log_audit(
          actor:     @reviewed_by,
          auditable: @request,
          action:    "pay",
          changes:   { status: ["approved", "paid"] },
          metadata:  { amount: @request.amount, paid_at: paid_at, note: @response_note }.compact
        )
      end

      return err(NOT_PAYABLE) if refused

      if blocked
        # Outside the rolled-back transaction, so the attempt stays on record.
        log_audit(actor: @reviewed_by, auditable: @request, action: "pay_blocked",
                  metadata: { amount: @request.amount, reason: blocked })
        return err(blocked)
      end

      Result.new(success: true, request: @request)
    rescue ActiveRecord::RecordInvalid => e
      err(e.record.errors.full_messages.join(", "))
    end

    private

    # One transaction, request row first (F-A7): lock and re-check on the
    # committed state, then the status, the permission's payroll effect and the
    # audit — committed together or not at all (lock order: request → payroll
    # entry / line items).
    def approve_standard
      state_error = nil

      ActiveRecord::Base.transaction do
        state_error = locked_state_error
        raise ActiveRecord::Rollback if state_error

        @request.update!(
          status:        "approved",
          reviewed_by:   @reviewed_by,
          reviewed_at:   Time.current,
          response_note: @response_note
        )

        # The permission's payroll effect, through the Workforce contract (Pilot 9 M3).
        Requests::PermissionPayrollEffects.permission_approved(request: @request)

        log_audit(
          actor:     @reviewed_by,
          auditable: @request,
          action:    "approve",
          changes:   { status: ["pending", "approved"] },
          metadata:  { request_type: @request.request_type, response_note: @response_note }
        )
      end

      return err(state_error) if state_error

      Result.new(success: true, request: @request)
    rescue ActiveRecord::RecordInvalid => e
      err(e.record.errors.full_messages.join(", "))
    end

    def approve_punch_correction
      final = parse_approved_at
      return err(I18n.t("requests.errors.invalid_approved_date")) if final == :invalid

      final_date, final_time = final || [ @request.proposed_punch_date, @approved_time.presence || @request.proposed_time ]

      # Every check runs on the FINAL reviewer-selected datetime.
      assessment = PunchCorrectionAssessment.for(@request, date: final_date, time_str: final_time)
      return err(assessment.punch_order_error) if assessment.punch_order_invalid?
      if assessment.requires_confirmation? && !@confirm_out_of_window
        return err(I18n.t("requests.errors.attendance_window_confirmation_required"))
      end

      applier_error = nil
      approval      = nil

      ActiveRecord::Base.transaction do
        # Lock the request row before acting on it (lock order: request → payroll
        # period, the latter taken by the attendance & payroll effect), then
        # re-check what the checks above saw: a concurrent approval, rejection or
        # cancellation committed since this copy was loaded wins.
        applier_error = locked_state_error
        raise ActiveRecord::Rollback if applier_error

        update_attrs = {
          status:        "approved",
          reviewed_by:   @reviewed_by,
          reviewed_at:   Time.current,
          response_note: @response_note
        }
        # Stored as one datetime: exactly the moment the applier will write.
        update_attrs[:approved_punch_at] = assessment.effective_at
        @request.update!(update_attrs)

        result = Requests::PunchCorrectionApplier.call(request: @request, actor: @reviewed_by)
        unless result.success?
          applier_error = result.error
          raise ActiveRecord::Rollback
        end
        approval = result.approval
      end

      return err(applier_error) if applier_error

      log_audit(
        actor:     @reviewed_by,
        auditable: @request,
        action:    "approve",
        changes:   { status: ["pending", "approved"] },
        metadata:  {
          request_type:    @request.request_type,
          correction_type: @request.correction_type,
          approved_time:   @request.approved_time,
          proposed_time:   @request.proposed_time,
          response_note:   @response_note,
          punch_review:    punch_review_metadata(final_date, final_time),
          attendance_window: assessment.audit_metadata.merge(
            confirmed_by_reviewer:       assessment.requires_confirmation?,
            resulting_worked_minutes:    approval&.worked_minutes,
            resulting_duration_severity: approval&.duration_severity
          )
        }
      )

      Result.new(success: true, request: @request)
    rescue ActiveRecord::RecordInvalid => e
      err(e.record.errors.full_messages.join(", "))
    end

    def parse_approved_at
      self.class.parse_approved_at(@approved_at, business: @request.user.business)
    end

    # A fingerprint correction without a correction type: the punches the
    # reviewer's (else the employee's) times change — judged against the record
    # read at submission — are applied; the others are left exactly as they are.
    # Every check runs on those final values, the request row is locked first
    # and the attendance effect refuses a record changed since submission.
    def approve_punch_edit
      edit = @request.punch_edit(check_in_time: @approved_check_in_time.presence || @request.requested_check_in_time,
                                 check_out_time: @approved_check_out_time.presence || @request.requested_check_out_time)
      return err(punch_edit_error(edit.error)) unless edit.valid?

      assessment = PunchCorrectionAssessment.for(@request, check_in_time: edit.check_in_time,
                                                           check_out_time: edit.check_out_time)
      return err(I18n.t("requests.errors.approval_attendance_record_deleted")) if assessment.submitted_record_deleted?
      return err(I18n.t("requests.errors.approval_attendance_changed")) if assessment.attendance_changed_since_submission?
      return err(assessment.punch_order_error) if assessment.punch_order_invalid?
      if assessment.requires_confirmation? && !@confirm_out_of_window
        return err(I18n.t("requests.errors.attendance_window_confirmation_required"))
      end

      applier_error = nil
      approval      = nil

      ActiveRecord::Base.transaction do
        applier_error = locked_state_error
        raise ActiveRecord::Rollback if applier_error

        @request.update!(
          status:               "approved",
          reviewed_by:          @reviewed_by,
          reviewed_at:          Time.current,
          response_note:        @response_note,
          approved_check_in_at:  edit.changes[:check_in],
          approved_check_out_at: edit.changes[:check_out]
        )

        result = Requests::PunchCorrectionApplier.call(request: @request, actor: @reviewed_by)
        unless result.success?
          applier_error = result.error
          raise ActiveRecord::Rollback
        end
        approval = result.approval
      end

      if applier_error
        @request.reload
        return err(applier_error)
      end

      log_audit(
        actor:     @reviewed_by,
        auditable: @request,
        action:    "approve",
        changes:   { status: [ "pending", "approved" ] },
        metadata:  punch_edit_audit_metadata(edit, assessment, approval)
      )

      Result.new(success: true, request: @request)
    rescue ActiveRecord::RecordInvalid => e
      err(e.record.errors.full_messages.join(", "))
    end

    def punch_edit_error(error)
      case error
      when :invalid_time      then I18n.t("requests.errors.invalid_approved_date")
      when :equal_times       then I18n.t("requests.errors.approved_departure_equals_attendance")
      when :no_change         then I18n.t("requests.errors.approval_no_punch_change")
      when :check_in_required then I18n.t("requests.errors.approval_check_in_required")
      else I18n.t("requests.errors.check_out_not_after_check_in")
      end
    end

    # What was there, what was asked, what the reviewer changed and what was
    # applied — the audit row reads on its own.
    def punch_edit_audit_metadata(edit, assessment, approval)
      requested = @request.punch_edit.changes
      {
        request_type:         @request.request_type,
        work_date:            @request.requested_for_date.iso8601,
        original:             { record_found: @request.submitted_record_found,
                                attendance_record_id: @request.submitted_attendance_record_id,
                                check_in_at: @request.submitted_check_in_at&.iso8601,
                                check_out_at: @request.submitted_check_out_at&.iso8601 },
        requested:            { check_in_time: @request.requested_check_in_time,
                                check_out_time: @request.requested_check_out_time,
                                changed_punches: requested.keys.map(&:to_s) },
        reviewer:             { check_in_time: edit.check_in_time, check_out_time: edit.check_out_time,
                                modified: edit.changes != requested,
                                reviewer_id: @reviewed_by.id, reviewer_name: @reviewed_by.full_name },
        applied:              edit.changes.transform_keys(&:to_s).transform_values(&:iso8601),
        changed_punches:      edit.changes.keys.map(&:to_s),
        attendance_record_id: approval&.record_id,
        record_created:       approval&.created == true,
        response_note:        @response_note,
        attendance_window:    assessment.audit_metadata.merge(
          confirmed_by_reviewer:       assessment.requires_confirmation?,
          resulting_worked_minutes:    approval&.worked_minutes,
          resulting_duration_severity: approval&.duration_severity
        )
      }
    end

    # Locks and reloads the request, then repeats approve's / reject's own checks
    # on the committed state; nil when it may still be reviewed.
    def locked_state_error
      @request.lock!
      return "Request is already #{@request.status}" unless @request.pending?

      Approvals::SelfApproval.error_message if self_approval?
    end

    # Employee proposal vs reviewer-selected final punch, for the audit trail.
    # The reviewer and the moment are the audit row's actor / created_at, and are
    # repeated here so the entry reads on its own.
    def punch_review_metadata(final_date, final_time)
      proposed_date = @request.proposed_punch_date
      proposed_time = @request.proposed_time
      date_changed  = final_date != proposed_date
      time_changed  = EmployeeRequest.normalized_clock(final_time) != EmployeeRequest.normalized_clock(proposed_time)
      proposed_at = PunchCorrectionApplier.effective_punch_at(request: @request, date: proposed_date,
                                                             time_str: proposed_time)
      {
        proposed_at:   proposed_at&.iso8601,  final_at:      @request.approved_punch_at&.iso8601,
        datetime_changed: date_changed || time_changed,
        proposed_date: proposed_date.iso8601, proposed_time: proposed_time,
        final_date:    final_date.iso8601,    final_time:    final_time,
        date_changed:  date_changed,          time_changed:  time_changed,
        change:        if date_changed && time_changed then "date_and_time"
                       elsif date_changed then "date"
                       elsif time_changed then "time"
                       else "none"
                       end,
        reviewer_id:   @reviewed_by.id,
        reviewer_name: @reviewed_by.full_name,
        reviewed_at:   @request.reviewed_at&.iso8601
      }
    end

    # Backstop for direct service/API calls (the policy already hides the UI):
    # neither the employee the request is for nor the user who submitted it (an
    # approver acting on their behalf, SEC-P10-1) may approve or reject it.
    # Legacy requests without a recorded submitter keep the employee-only rule.
    def self_approval?
      [ @request.user_id, @request.submitted_by_id ].any? do |requester|
        Approvals::SelfApproval.by_requester?(approver: @reviewed_by, requester: requester)
      end
    end

    def payable?
      @request.salary_advance? && @request.approved? && @request.advance.nil?
    end

    def err(message)
      Result.new(success: false, error: message)
    end
  end
end
