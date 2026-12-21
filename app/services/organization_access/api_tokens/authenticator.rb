module OrganizationAccess
  module ApiTokens
    # Resolves a Bearer access token to its user and session (design §6.2), or
    # nil. Every refusal is opaque to the client; the reason is never derived
    # from or logged with token material.
    module Authenticator
      Result = Data.define(:user, :session)

      module_function

      def call(token:, ip: nil, now: Time.current)
        return nil unless token.to_s.start_with?(ACCESS_PREFIX) && token.to_s.length <= 100

        row = ApiAccessToken.includes(api_session: :user).find_by(token_digest: ApiTokens.digest(token))
        return nil if row.nil? || row.expires_at <= now

        session = row.api_session
        user = session.user
        return nil unless session.transport == "bearer" && session.live?(now) && user&.active_for_authentication?
        return integrity_refusal(session) unless session.business_id == user.business_id
        return nil unless credential_current?(session, user)

        touch(session, ip, now)
        Result.new(user: user, session: session)
      end

      # Phone sessions have their own conditions (generations, trusted number).
      def credential_current?(session, user)
        return PhoneSession.usable?(session, user) if PhoneSession.phone?(session)

        ActiveSupport::SecurityUtils.secure_compare(session.credential_fingerprint, ApiTokens.fingerprint(user))
      end

      # last_used_* at most once a minute per session (no hot-row contention).
      def touch(session, ip, now)
        ApiSession.where(id: session.id).where("last_used_at IS NULL OR last_used_at < ?", now - 1.minute)
                  .update_all(last_used_at: now, last_used_ip: ip)
      end

      def integrity_refusal(session)
        Rails.error.report(StandardError.new("api session business mismatch"), handled: true,
                                                                               context: { api_session: session.public_id })
        nil
      end
    end
  end
end
