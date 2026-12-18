module OrganizationAccess
  module Identity
    module Google
      # Resolves a verified Google ID token to the WorkPulse user it is LINKED
      # to (docs/architecture/google_sign_in.md §7). The caller then issues the
      # existing WorkPulse session (Devise sign_in) or API tokens (ApiTokens::Issuer)
      # — Google is never the session authority.
      #
      # Refused with the same :invalid outcome, whatever the reason: an invalid,
      # expired or foreign token; a wrong, used or expired nonce; a Google
      # account that is not linked (G-1: no account is created or linked here,
      # and the email is never used to find one); a deactivated account; an
      # account still pending activation. :unavailable only when Google's keys
      # cannot be obtained. The reason goes to the log, never to the client.
      class SignIn
        Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

        PURPOSE = "sign_in".freeze

        def initialize(verifier: IdTokenVerifier.new)
          @verifier = verifier
        end

        def call(id_token:, nonce:, now: Time.current)
          return refuse(:nonce) unless Nonces.usable?(nonce: nonce, purpose: PURPOSE, now: now)

          verified = @verifier.call(id_token: id_token, nonce: nonce)
          return refuse(verified.error == :unavailable ? :unavailable : :token, error: verified.error) unless verified.ok?
          return refuse(:nonce) unless Nonces.consume!(nonce: nonce, purpose: PURPOSE, now: now)

          identity = ExternalIdentity.live.includes(:user).find_by(provider: PROVIDER, subject: verified.record.subject)
          return refuse(:not_linked) if identity.nil?

          user = identity.user
          return refuse(:account) unless eligible?(user, identity)

          ExternalIdentity.where(id: identity.id).update_all(last_sign_in_at: now)
          Result.new(ok: true, record: user)
        end

        private

        # The same account rules as the password login (active_for_authentication?),
        # plus: an account still pending activation (no password yet) is never
        # signed in through Google.
        def eligible?(user, identity)
          user.present? && user.active_for_authentication? && !user.pending_activation? &&
            identity.business_id == user.business_id
        end

        def refuse(reason, error: :invalid)
          Rails.logger.info({ event: "google_sign_in.refused", reason: reason }.to_json)
          Result.new(ok: false, error: error == :unavailable ? :unavailable : :invalid)
        end
      end
    end
  end
end
