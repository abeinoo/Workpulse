module OrganizationAccess
  module ApiTokens
    # Creates the API-only browser session of a phone sign-in
    # (docs/architecture/phone_otp_sign_in.md §8.6): an ApiSession whose one
    # credential travels in the phone cookie. It has no refresh token; the idle
    # expiry slides on use (CookieAuthenticator.touch).
    #
    # Runs inside the caller's transaction, which holds the user row lock and has
    # just compared `generations` with the current ones.
    class CookieIssuer
      include AuditLoggable

      Issued = Data.define(:credential, :session)

      # replaces: the phone cookie the browser already holds, if any.
      def call(user:, generations:, ip: nil, replaces: nil)
        raise ArgumentError, "CookieIssuer must run inside the sign-in transaction" unless ApiSession.connection.transaction_open?

        now = Time.current
        replace_browser_session(replaces)
        SessionLimit.make_room!(user, now)
        session = ApiSession.create!(
          public_id: SecureRandom.uuid, business_id: user.business_id, user: user, transport: "cookie",
          sign_in_method: PhoneSession::SIGN_IN_METHOD, **generations,
          credential_fingerprint: ApiTokens.phone_fingerprint(user), device_platform: "web",
          last_used_at: now, last_used_ip: ip,
          absolute_expires_at: now + ABSOLUTE_TTL, idle_expires_at: now + IDLE_TTL
        )
        credential = ApiTokens.generate(COOKIE_PREFIX)
        ApiAccessToken.create!(api_session: session, business_id: session.business_id,
                               token_digest: ApiTokens.cookie_digest(credential), digest_version: DIGEST_VERSION,
                               expires_at: session.absolute_expires_at, created_at: now)
        log_audit(actor: user, auditable: session, action: "api_session_created",
                  metadata: { session: session.public_id, device_platform: session.device_platform,
                              method: PhoneSession::SIGN_IN_METHOD, realm: "api_cookie" })
        Issued.new(credential: credential, session: session)
      end

      private

      # Audited to the account the earlier session belongs to, which may be
      # another employee's, even in another business.
      def replace_browser_session(credential)
        previous = CookieAuthenticator.session_for(credential)
        Revoker.revoke!(session: previous, reason: :replaced_by_login, actor: previous.user) if previous&.live?
      end
    end
  end
end
