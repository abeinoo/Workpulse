module OrganizationAccess
  module Identity
    # Google Sign-In (docs/architecture/google_sign_in.md; owner decisions
    # G-1…G-6, 2026-12-18). Google is an external OpenID Connect identity
    # provider only: WorkPulse verifies Google's ID token itself, maps its
    # stable `sub` to an already linked account and then issues its OWN cookie
    # session or API tokens. No account is ever created or linked through
    # Google alone (G-1), and no Google client secret is used anywhere.
    module Google
      PROVIDER = "google".freeze
      ISSUERS  = [ "https://accounts.google.com", "accounts.google.com" ].freeze
      JWKS_URI = "https://www.googleapis.com/oauth2/v3/certs".freeze
      ALGORITHM = "RS256".freeze
      MAX_ID_TOKEN_LENGTH = 4096
      CLOCK_SKEW = 30.seconds

      # Raised when Google's signing keys cannot be obtained and no usable
      # cached key exists (provider outage) — answered 503, never a sign-in.
      class Unavailable < StandardError; end

      module_function

      # Explicit activation (G-6): on only when config/google_sign_in.yml
      # enables it AND at least one client id is configured.
      def enabled? = config[:enabled] == true && client_ids.any?

      # The accepted `aud` values. GOOGLE_SIGN_IN_CLIENT_IDS overrides the file.
      def client_ids
        from_env = ENV["GOOGLE_SIGN_IN_CLIENT_IDS"].to_s.split(",").map(&:strip).compact_blank
        from_env.presence || Array(config[:client_ids]).map(&:to_s).compact_blank
      end

      # Whether Google is authoritative for the token's email address, so that
      # `email_verified` proves the person controls it NOW (Google's guidance on
      # using the email claim as an identifier): a @gmail.com account, or a
      # Google Workspace account whose `hd` claim is the address's own domain.
      # Other Google accounts carry an address Google checked once but does not
      # own (its ownership can since have changed), so it never proves control
      # for automatic linking (docs/architecture/authentication_modernization.md §6).
      def authoritative_email?(claims)
        email = claims.email.to_s
        return false unless claims.email_verified == true && email.count("@") == 1

        domain = email.split("@", 2).last
        domain == "gmail.com" || (claims.hosted_domain.present? && claims.hosted_domain == domain)
      end

      # Read once per process (restart to change), like Identity::Flags.
      def config = @config ||= Rails.application.config_for(:google_sign_in)

      # Keyed HMAC (secret_key_base-derived, never stored) for nonce digests
      # and link bindings — no plaintext nonce or user id in the nonce table.
      def digest(purpose, value)
        OpenSSL::HMAC.hexdigest("SHA256", key("google-sign-in/#{purpose}/v1"), value.to_s)
      end

      def key(purpose)
        @keys ||= {}
        @keys[purpose] ||= Rails.application.key_generator.generate_key(purpose, 32)
      end
    end
  end
end
