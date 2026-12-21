module OrganizationAccess
  # API token authentication (docs/api/token-authentication-design.md, PR #223;
  # owner decisions T-1…T-7, 2026-12-10). Constants and the keyed digests.
  module ApiTokens
    ACCESS_PREFIX  = "wpa_".freeze
    REFRESH_PREFIX = "wpr_".freeze
    COOKIE_PREFIX  = "wpc_".freeze # the phone sign-in cookie; never a Bearer token

    ACCESS_TTL       = 15.minutes # T-1
    IDLE_TTL         = 30.days    # T-1
    ABSOLUTE_TTL     = 90.days    # T-1
    REFRESH_GRACE    = 10.seconds # T-2
    MAX_LIVE_SESSIONS = 10        # T-3
    REQUESTS_PER_MINUTE = 600     # T-5 (log-only)
    SESSION_RETENTION = 1.year    # T-6 — after the session ended
    IP_RETENTION      = 90.days   # T-6 — from the moment the IP was collected

    DIGEST_VERSION = 1

    Pair = Data.define(:access_token, :access_token_expires_at, :refresh_token, :refresh_token_expires_at, :session)

    module_function

    # Explicit activation (audit M5): on only when config/api_tokens.yml
    # enables it AND Active Record encryption is configured (the refresh grace
    # payload is encrypted). Otherwise token endpoints answer 404 and Bearer
    # tokens are refused.
    def enabled? = configured_on? && EncryptionReadiness.ready?

    def configured_on? = Rails.application.config_for(:api_tokens)[:enabled] == true

    def generate(prefix) = "#{prefix}#{SecureRandom.urlsafe_base64(32)}"

    # HMAC-SHA256 with a key derived from secret_key_base (never stored).
    def digest(token) = OpenSSL::HMAC.hexdigest("SHA256", key("api-token-digest/v1"), token.to_s)

    # A separate key, so a cookie value looked up as a Bearer token (or the
    # reverse) matches no row.
    def cookie_digest(credential) = OpenSSL::HMAC.hexdigest("SHA256", key("api-cookie-digest/v1"), credential.to_s)

    # The CSRF token of one phone cookie session: derived from its credential, so
    # nothing is stored and it ends with the cookie.
    def phone_csrf_token(credential)
      Base64.urlsafe_encode64(OpenSSL::HMAC.digest("SHA256", key("phone-api-csrf/v1"), credential.to_s), padding: false)
    end

    # Phone sessions are bound to the password AND to the trusted number that
    # was proved. Defence in depth: the user generation decides first.
    def phone_fingerprint(user)
      phone = Identity::Destination.canonical(user.phone_number, business: user.business)
      parts = [ user.authenticatable_salt.to_s, Identity::Destination.digest(phone.to_s),
                user.contact_recoverable?("phone_number") ? "trusted" : "untrusted" ]
      OpenSSL::HMAC.hexdigest("SHA256", key("api-token-fingerprint/phone-v1"), parts.join("\0"))
    end

    # Binds a session to the user's current password (Devise authenticatable_salt).
    def fingerprint(user) = OpenSSL::HMAC.hexdigest("SHA256", key("api-token-fingerprint/v1"), user.authenticatable_salt.to_s)

    def install_digest(install_id)
      return nil if install_id.blank?

      OpenSSL::HMAC.hexdigest("SHA256", key("api-token-install/v1"), install_id.to_s)
    end

    def key(purpose)
      @keys ||= {}
      @keys[purpose] ||= Rails.application.key_generator.generate_key(purpose, 32)
    end
  end
end
