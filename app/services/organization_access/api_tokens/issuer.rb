module OrganizationAccess
  module ApiTokens
    # Sign-in on a device (design §6.1): under the user row lock, replace this
    # install's live session, keep at most 10 live sessions by revoking the
    # least recently used (T-3), create the session and its first token pair,
    # audit (no token material). Credentials are checked by the caller exactly
    # like /auth/login.
    class Issuer
      include AuditLoggable

      # generations: given only by phone sign-in — the values its challenge was
      # issued with. They mark the session as phone-originated and bind it.
      def call(user_id:, device: {}, ip: nil, generations: nil)
        pair = nil
        User.transaction do
          user = User.lock.find(user_id)
          now = Time.current
          install = ApiTokens.install_digest(device[:install_id])
          replace_install_session(user, install, now) if install
          SessionLimit.make_room!(user, now)

          session = ApiSession.create!(
            public_id: SecureRandom.uuid, business_id: user.business_id, user: user,
            **origin(user, generations),
            device_name: device[:name].to_s.strip.first(100).presence,
            device_platform: ApiSession::PLATFORMS.include?(device[:platform].to_s) ? device[:platform].to_s : "other",
            app_version: device[:app_version].to_s.strip.first(32).presence,
            client_install_digest: install, last_used_at: now, last_used_ip: ip,
            absolute_expires_at: now + ABSOLUTE_TTL, idle_expires_at: now + IDLE_TTL
          )
          pair = TokenPair.create!(session, generation: 1, now: now)
          log_audit(actor: user, auditable: session, action: "api_session_created",
                    metadata: { session: session.public_id, device_platform: session.device_platform,
                                device_name: session.device_name, method: session.sign_in_method }.compact)
        end
        pair
      end

      private

      def origin(user, generations)
        return { credential_fingerprint: ApiTokens.fingerprint(user) } if generations.nil?

        { credential_fingerprint: ApiTokens.phone_fingerprint(user), sign_in_method: PhoneSession::SIGN_IN_METHOD,
          **generations }
      end

      def replace_install_session(user, install, now)
        ApiSession.unrevoked.where(user_id: user.id, client_install_digest: install)
                  .update_all(revoked_at: now, revoked_reason: "replaced_by_login", revoked_by_id: user.id, updated_at: now)
      end
    end
  end
end
