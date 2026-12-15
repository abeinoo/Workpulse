module Performance
  # Records or revises a performance observation — the single write path for
  # the Performance → Observations screens and /api/v1.
  #
  # Authorization (PerformanceObservationPolicy#create? / #update?) is the
  # caller's. The service loads the observation inside the actor's business,
  # stamps the observer on create, and refuses an employee outside
  # PerformanceObservationPolicy.observable_employees (the same list the form's
  # picker offers). Every create / revision is audited with log_audit! — a
  # revision overwrites the row, so the audit entry is the only record of the
  # previous values.
  class ObservationSaver
    include AuditLoggable

    Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

    ATTRIBUTES = %w[employee_id evaluation_criterion_id observation_date observation_type note].freeze

    def initialize(actor:, attributes:, observation_id: nil)
      @actor          = actor
      @attributes     = attributes.to_h.stringify_keys.slice(*ATTRIBUTES)
      @observation_id = observation_id
    end

    def call
      observation = load_observation
      creating    = observation.new_record?
      observation.assign_attributes(@attributes)
      return out_of_scope(observation) unless employee_allowed?(observation)

      ActiveRecord::Base.transaction do
        observation.save!
        log_audit!(actor: @actor, auditable: observation,
                   action: creating ? "performance_observation_created" : "performance_observation_updated",
                   changes: audit_changes(observation.saved_changes),
                   metadata: { employee_id: observation.employee_id, observed_by_id: observation.observed_by_id })
      end
      Result.new(ok: true, record: observation)
    rescue ActiveRecord::RecordInvalid => e
      Result.new(ok: false, record: e.record, error: e.record.errors.full_messages.to_sentence)
    rescue AuditLoggable::AuditWriteFailed
      observation.errors.add(:base, I18n.t("performance.observation_writes.audit_failed"))
      Result.new(ok: false, record: observation, error: I18n.t("performance.observation_writes.audit_failed"))
    end

    private

    def load_observation
      scope = PerformanceObservation.where(business_id: @actor.business_id)
      return scope.find(@observation_id) if @observation_id

      scope.new(observed_by: @actor)
    end

    # Only a new or changed employee is checked: revising the note of an older
    # observation never fails because the employee has since left the scope.
    def employee_allowed?(observation)
      return true if observation.employee_id.blank?
      return true unless observation.new_record? || observation.will_save_change_to_employee_id?

      PerformanceObservationPolicy.observable_employees(@actor).exists?(id: observation.employee_id)
    end

    def out_of_scope(observation)
      observation.validate
      observation.errors.add(:employee, I18n.t("performance.observation_writes.employee_out_of_scope"))
      Result.new(ok: false, record: observation, error: observation.errors.full_messages.to_sentence)
    end

    def audit_changes(saved_changes)
      saved_changes.slice(*ATTRIBUTES).transform_values { |(before, after)| { from: before, to: after } }
    end
  end
end
