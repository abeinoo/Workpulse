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
          return render_google_failure(result.error) unless result.ok?

          user = result.record
          pair = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: device_params, ip: request.remote_ip)
          render_api_success(token_body(pair).merge(user: user_payload(user)), status: :created)
        end

        private

        # The body of POST /api/v1/auth/tokens (Auth::TokensController#token_body);
        # pinned equal by spec/requests/api/v1/auth/google_sign_in_spec.rb.
        def token_body(pair)
          { access_token: pair.access_token, access_token_expires_at: pair.access_token_expires_at.iso8601,
            refresh_token: pair.refresh_token, refresh_token_expires_at: pair.refresh_token_expires_at.iso8601,
            session: { id: pair.session.public_id } }
        end

        def device_params
          device = params[:device]
          return {} unless device.respond_to?(:permit)

          device.permit(:name, :platform, :app_version, :install_id).to_h.symbolize_keys
        end
      end
    end
  end
end
