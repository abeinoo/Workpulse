module OrganizationAccess
  module Identity
    # Writes one per-business OTP flow override under the business row lock and
    # audits it (actor: an owner of that business — the rollout is an explicit,
    # traceable decision; no business is switched over implicitly).
    class FlagChange
      include AuditLoggable

      def call(business:, flow:, value:, actor:)
        flow = flow.to_s
        raise ArgumentError, "unknown OTP flow" unless Flags::FLOWS.include?(flow)
        # Off or unset only: phone sign-in is not available in this release.
        raise ArgumentError, "phone sign-in cannot be switched on in this release" if flow == Flags::PHONE_SIGN_IN && value
        raise ArgumentError, "the actor must own the business" unless actor&.business_id == business.id && actor.owner?

        Business.transaction do
          locked = Business.lock.find(business.id)
          before = locked.otp_flow_overrides[flow]
          locked.assign_otp_flow_override(flow, value)
          locked.save!
          log_audit!(actor: actor, auditable: locked, action: "otp_flow_changed",
                     changes: { "otp_flows.#{flow}" => [ before, value ] })
          locked
        end
      end
    end
  end
end
