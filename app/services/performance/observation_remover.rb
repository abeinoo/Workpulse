module Performance
  # Deletes a performance observation (author or owner, via
  # PerformanceObservationPolicy#destroy?, checked by the caller). The row is
  # gone afterwards, so the deletion is audited with log_audit! carrying a full
  # snapshot; if that entry cannot be written nothing is deleted.
  class ObservationRemover
    include AuditLoggable

    Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

    SNAPSHOT = %w[id employee_id observed_by_id evaluation_criterion_id observation_date observation_type note created_at].freeze

    def initialize(actor:, observation_id:)
      @actor          = actor
      @observation_id = observation_id
    end

    def call
      observation = PerformanceObservation.where(business_id: @actor.business_id).find(@observation_id)
      ActiveRecord::Base.transaction do
        log_audit!(actor: @actor, auditable: observation, action: "performance_observation_deleted",
                   metadata: { snapshot: observation.attributes.slice(*SNAPSHOT).transform_values { _1.respond_to?(:iso8601) ? _1.iso8601 : _1 } })
        observation.destroy!
      end
      Result.new(ok: true, record: observation)
    rescue AuditLoggable::AuditWriteFailed
      Result.new(ok: false, record: observation, error: I18n.t("performance.observation_writes.destroy_audit_failed"))
    end
  end
end
