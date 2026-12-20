module Api
  module V1
    module Auth
      # POST /api/v1/auth/google/tokens — Google Sign-In into the existing API
      # token realm (docs/architecture/google_sign_in.md §10.3): the session and
      # token pair come from OrganizationAccess::ApiTokens::Issuer exactly as for
      # POST /api/v1/auth/tokens (same body, lifetimes, session limit, refresh,
      # revocation and logout). 404 while API tokens are disabled.
      class GoogleTokensController < BaseController
        standard_api_contract!
        include GoogleResponses
        include LoginPayload
        include TokenResponse

        before_action -> { render_api_error(:not_found) unless OrganizationAccess::ApiTokens.enabled? }

        skip_before_action :authenticate_user!
        skip_api_authorization_check :create,
                                     reason: "authentication flow: issues the caller's own API session from a verified Google ID token; no record access"

        rate_limit to: 20, within: 5.minutes, only: :create, name: "google-tokens-ip",
                   by: :google_ip_key, with: -> { render_rate_limited(retry_after: 5.minutes) },
                   store: Api::RateLimitStore

        def create
          result = OrganizationAccess::Identity::Google::SignIn.new.call(id_token: params.require(:id_token),
                                                                       nonce: params.require(:nonce))
          return render_google_failure(result.error, account: result.record) unless result.ok?

          issue_api_tokens(result.record)
        end
      end
    end
  end
end
