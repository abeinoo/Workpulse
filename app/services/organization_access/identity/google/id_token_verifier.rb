module OrganizationAccess
  module Identity
    module Google
      # Verifies a Google OpenID Connect ID token with the `jwt` library — no
      # custom cryptography (docs/architecture/google_sign_in.md §5):
      #
      # * signature: RS256 only, key chosen by kid from Google's JWKS (KeySet);
      #   `alg: none`, HS256 and every other algorithm are refused by the
      #   library before any key is used;
      # * iss: https://accounts.google.com or accounts.google.com;
      # * aud: one of the configured client ids; with several audiences, azp
      #   must be a configured client id too (OIDC Core §3.1.3.7);
      # * exp / iat / nbf: checked with 30 seconds of clock skew;
      # * nonce: required, compared in constant time with the nonce the caller
      #   was issued (single use is enforced by Nonces, not here);
      # * sub: required, non-blank string of at most 255 characters;
      # * hd: read (never required) — the Workspace domain, for
      #   Google.authoritative_email?.
      #
      # Only a Google ID token is accepted; an access token is not a JWT signed
      # by these keys and fails verification. The token is never logged.
      class IdTokenVerifier
        Claims = Data.define(:subject, :email, :email_verified, :hosted_domain)
        Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

        REQUIRED_CLAIMS = %w[iss aud sub exp iat nonce].freeze

        def initialize(key_set: KeySet.shared, client_ids: Google.client_ids)
          @key_set = key_set
          @client_ids = client_ids
        end

        def call(id_token:, nonce:)
          token = id_token.to_s
          return failure(:invalid) if token.empty? || token.length > MAX_ID_TOKEN_LENGTH || nonce.to_s.empty?
          return failure(:invalid) if @client_ids.empty?

          payload, = JWT.decode(token, nil, true,
                                algorithms: [ ALGORITHM ], jwks: @key_set.loader,
                                iss: ISSUERS, verify_iss: true,
                                aud: @client_ids, verify_aud: true,
                                verify_expiration: true, verify_not_before: true, verify_iat: true,
                                required_claims: REQUIRED_CLAIMS, leeway: CLOCK_SKEW.to_i)

          return failure(:invalid) unless authorized_party?(payload) && subject?(payload["sub"])
          return failure(:invalid) unless nonce_matches?(payload["nonce"], nonce)

          Result.new(ok: true, record: Claims.new(subject: payload["sub"], email: email_of(payload),
                                                  email_verified: [ true, "true" ].include?(payload["email_verified"]),
                                                  hosted_domain: hosted_domain_of(payload)))
        rescue JWT::DecodeError
          failure(:invalid)
        rescue Unavailable
          failure(:unavailable)
        end

        private

        # A single audience (already checked against the configured client ids)
        # is enough; an Android token carries its own client id in azp and the
        # web (server) client id in aud. Several audiences need a configured azp.
        def authorized_party?(payload)
          return true if Array(payload["aud"]).one?

          payload["azp"].is_a?(String) && @client_ids.include?(payload["azp"])
        end

        def subject?(sub) = sub.is_a?(String) && sub.strip.present? && sub.length <= 255

        def nonce_matches?(claimed, expected)
          claimed.is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(claimed, expected.to_s)
        end

        def email_of(payload)
          email = payload["email"]
          email.is_a?(String) && email.length <= 320 ? email.strip.downcase : nil
        end

        # The Google Workspace domain (`hd`), present only for Workspace accounts.
        def hosted_domain_of(payload)
          hd = payload["hd"]
          hd.is_a?(String) && hd.length <= 253 ? hd.strip.downcase.presence : nil
        end

        def failure(error) = Result.new(ok: false, error: error)
      end
    end
  end
end
