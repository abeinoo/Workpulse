module OrganizationAccess
  # The only writer of a business's "Accept Employee Join Requests" decision
  # (Business#accepts_join_requests?; read through JoinRequestIntake).
  #
  # Allowed for the owner, or an administrator RegistrationRequestPolicy
  # #manage_intake? allows, of the same business — re-checked here under the
  # business row lock. Only this one settings key changes: no OTP flow
  # switch, no messaging configuration, and no join request (switching off
  # leaves every submitted request exactly as it was; reviewers still decide
  # them). The audit entry is fail-closed (log_audit!) in the same
  # transaction, with the value before and after: if it cannot be written,
  # nothing changes.
  class JoinRequestIntakeSetting
    include AuditLoggable

    Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

    # Only an explicit true / false (or the form's "1" / "0") — never a
    # truthy guess for an unknown value.
    VALUES = { true => true, false => false, "1" => true, "0" => false, "true" => true, "false" => false }.freeze

    def self.call(business_id:, actor:, accepting:)
      new(business_id: business_id, actor: actor, accepting: accepting).call
    end

    def self.permitted?(actor, business)
      return false if actor.nil? || business.nil? || actor.business_id != business.id

      RegistrationRequestPolicy.new(actor, RegistrationRequest).manage_intake?
    end

    def initialize(business_id:, actor:, accepting:)
      @business_id = business_id
      @actor       = actor
      @accepting   = VALUES.fetch(accepting, nil)
    end

    def call
      return failure(:invalid) if @accepting.nil?
      return failure(:not_authorized) if @actor.nil?

      ActiveRecord::Base.transaction do
        business = Business.lock.find_by(id: @business_id)
        return failure(:not_authorized) unless self.class.permitted?(@actor, business)

        before = business.accepts_join_requests?
        return failure(:unchanged, business) if before == @accepting

        business.assign_join_requests_setting(@accepting)
        business.save!
        log_audit!(actor: @actor, auditable: business, action: "join_request_intake_changed",
                   changes: { Business::JOIN_REQUESTS_SETTING => [ before, @accepting ] },
                   metadata: { accept_join_requests: @accepting })
        Result.new(ok: true, record: business)
      end
    rescue ActiveRecord::RecordInvalid, AuditLoggable::AuditWriteFailed => e
      failure(:failed, e.try(:record))
    end

    private

    def failure(error, record = nil) = Result.new(ok: false, record: record, error: error)
  end
end
