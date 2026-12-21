module OrganizationAccess
  module ApiTokens
    # Resolves the phone sign-in cookie to its user and session, or nil
    # (docs/architecture/phone_otp_sign_in.md §8.6.2). Separate from the Bearer
    # Authenticator: another prefix, another digest key and transport 'cookie',
    # so neither credential ever works in the other's place.
    module CookieAuthenticator
      Result = Data.define(:user, :session)

      module_function

      # Nothing is extended here: the caller first proves that the request comes
      # from the page itself (Origin, CSRF token), then calls .touch.
      def call(credential:, now: Time.current)
        row = token_row(credential)
        return nil if row.nil? || row.expires_at <= now

        session = row.api_session
        user = session.user
        return nil unless session.transport == "cookie" && PhoneSession.phone?(session)
        return nil unless session.live?(now) && user&.active_for_authentication?
        return Authenticator.integrity_refusal(session) unless session.business_id == user.business_id
        return nil unless PhoneSession.usable?(session, user)

        Result.new(user: user, session: session)
      end

      # The session a cookie value belongs to, whatever its state.
      def session_for(credential)
        session = token_row(credential)&.api_session
        session if session&.transport == "cookie"
      end

      # O1: the idle expiry slides on use, at most once a minute and never past
      # the absolute expiry.
      def touch(session, ip, now: Time.current)
        ApiSession.unrevoked.where(id: session.id).where("last_used_at IS NULL OR last_used_at < ?", now - 1.minute)
                  .update_all([ "last_used_at = ?, last_used_ip = ?, idle_expires_at = LEAST(?, absolute_expires_at)",
                                now, ip, now + IDLE_TTL ])
      end

      def token_row(credential)
        value = credential.to_s
        return nil unless value.start_with?(COOKIE_PREFIX) && value.length <= 100

        ApiAccessToken.includes(api_session: :user).find_by(token_digest: ApiTokens.cookie_digest(value))
      end
    end
  end
end
