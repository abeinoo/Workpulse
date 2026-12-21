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
        raise ArgumentError, "the actor must own the business" unless actor&.business_id == business.id && actor.owner?
        # Production stays blocked while the application's database role can switch the guards off (R26).
        PhoneSignInDatabaseGuards.check! if flow == Flags::PHONE_SIGN_IN && value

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
