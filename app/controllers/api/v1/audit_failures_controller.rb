module Api
  module V1
    # Business audit-failure dashboard (R3.1), read-only — the /audit_failures
    # screens. monitor_audit_failures (owners implicitly) through
    # PendingAuditEventPolicy; events of the caller's business only, filtered
    # in the database. Operational columns only: the payload (which may hold
    # financial or personal values) is never selected (D30). No retry here.
    class AuditFailuresController < BaseController
      standard_api_contract!

      STATUSES = %w[open escalated resolved].freeze

      def index
        authorize PendingAuditEvent
        status = params[:status].presence || "open"
        return render_api_error(:bad_request, message: I18n.t("api.errors.bad_request")) unless STATUSES.include?(status)

        base   = policy_scope(PendingAuditEvent)
        counts = { open: base.unresolved.count, escalated: base.escalated_unresolved.count, resolved: base.resolved.count }
        events = filtered(base, status).operational.order(attempted_at: :desc, id: :desc)
        events, pagination = paginate_if_requested(events)

        meta = { counts: counts }
        meta[:pagination] = pagination if pagination
        render_api_success(events.map { serialize(_1) }, meta: meta)
      end

      def show
        event = policy_scope(PendingAuditEvent).operational.find(params[:id])
        authorize event
        attempts = event.attempt_records.order(:id).map do |attempt|
          { kind: attempt.kind, result: attempt.result, started_at: attempt.started_at.iso8601,
            finished_at: attempt.finished_at.iso8601, error_class: attempt.error_class, error_details: attempt.error_details }
        end
        render_api_success(serialize(event).merge(attempt_records: attempts))
      end

      private

      def filtered(base, status)
        case status
        when "escalated" then base.escalated_unresolved
        when "resolved"  then base.resolved
        else base.unresolved
        end
      end

      def serialize(event)
        {
          id: event.id, status: event.status.to_s, action: event.action,
          auditable_type: event.auditable_type, auditable_id: event.auditable_id,
          attempted_at: event.attempted_at.iso8601, attempts: event.attempts,
          consecutive_failures: event.consecutive_failures, last_error: event.last_error,
          last_error_details: event.last_error_details, last_attempt_at: event.last_attempt_at&.iso8601,
          next_attempt_at: event.next_attempt_at&.iso8601, escalated_at: event.escalated_at&.iso8601,
          resolved_at: event.resolved_at&.iso8601, audit_log_id: event.audit_log_id
        }
      end
    end
  end
end
