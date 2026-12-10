module OrganizationAccess
  module ApiTokens
    # Creates one access token and one refresh token (generation n) for a
    # session and returns their plaintexts — the only moment they exist.
    module TokenPair
      module_function

      def create!(session, generation:, now: Time.current)
        access  = ApiTokens.generate(ACCESS_PREFIX)
        refresh = ApiTokens.generate(REFRESH_PREFIX)
        access_expires = now + ACCESS_TTL
        refresh_row = ApiRefreshToken.create!(api_session: session, business_id: session.business_id,
                                              token_digest: ApiTokens.digest(refresh), digest_version: DIGEST_VERSION,
                                              generation: generation, expires_at: session.idle_expires_at, created_at: now)
        ApiAccessToken.create!(api_session: session, business_id: session.business_id,
                               token_digest: ApiTokens.digest(access), digest_version: DIGEST_VERSION,
                               expires_at: access_expires, created_at: now)
        Pair.new(access_token: access, access_token_expires_at: access_expires, refresh_token: refresh,
                 refresh_token_expires_at: refresh_row.expires_at, session: session)
      end
    end
  end
end
