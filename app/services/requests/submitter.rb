module Requests
  # Creates an EmployeeRequest and records who submitted it (SEC-P10-1, Pilot 10
  # unblock). The single entry point for creating requests from the web and the
  # API: the submitter is always the acting user, set here — never taken from
  # request params — and the creation is audited in the same transaction.
  #
  #   request.user         — the employee the request is FOR
  #   request.submitted_by — the actor (the employee, or an approver on behalf)
  #
  # Authorization (EmployeeRequestPolicy#create?) stays with the caller.
  # Returns true / false like ActiveRecord#save; validation errors stay on the
  # request.
  class Submitter
    include AuditLoggable

    def self.call(request:, actor:)
      new(request: request, actor: actor).call
    end

    def initialize(request:, actor:)
      @request = request
      @actor   = actor
    end

    def call
      @request.submitted_by = @actor

      ActiveRecord::Base.transaction do
        raise ActiveRecord::Rollback unless @request.save

        log_audit(
          actor:     @actor,
          auditable: @request,
          action:    "create",
          metadata:  {
            request_type:    @request.request_type,
            for_user_id:     @request.user_id,
            submitted_by_id: @request.submitted_by_id,
            on_behalf:       @request.user_id != @request.submitted_by_id
          }.merge(punch_correction_metadata)
        )
      end

      @request.persisted?
    end

    private

    # What the employee asked for, as submitted: the work date, the attendance
    # it was compared with (read on the server), the times entered and the
    # punches they change. Legacy corrections are no longer created.
    def punch_correction_metadata
      return {} unless @request.punch_edit?

      edit = @request.punch_edit
      {
        work_date:      @request.requested_for_date&.iso8601,
        original:       { record_found: @request.submitted_record_found,
                          attendance_record_id: @request.submitted_attendance_record_id,
                          check_in_at: @request.submitted_check_in_at&.iso8601,
                          check_out_at: @request.submitted_check_out_at&.iso8601 },
        requested:      { check_in_time: @request.requested_check_in_time,
                          check_out_time: @request.requested_check_out_time },
        changed_punches: edit.changes.keys.map(&:to_s),
        requested_at:   edit.changes.transform_keys(&:to_s).transform_values(&:iso8601),
        creates_record: edit.creates_record?
      }
    end
  end
end
