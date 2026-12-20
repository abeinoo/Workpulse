module Api
  module V1
    module Auth
      # POST /api/v1/auth/google/session — Google Sign-In into the existing
      # Devise cookie session (docs/architecture/google_sign_in.md §10.2): the
      # same sign_in, CSRF rotation, payload and logout (DELETE /auth/logout)
      # as POST /api/v1/auth/login. A browser needs its session's CSRF token,
      # exactly as for the password login.
      class GoogleSessionsController < BaseController
        standard_api_contract!
        include GoogleResponses
        include LoginPayload

        skip_before_action :authenticate_user!
        skip_api_authorization_check :create,
                                     reason: "authentication flow: signs the caller in with a verified Google ID token; no record access"

        rate_limit to: 20, within: 5.minutes, only: :create, name: "google-session-ip",
                   by: :google_ip_key, with: -> { render_rate_limited(retry_after: 5.minutes) },
                   store: Api::RateLimitStore

        # After the rate limit, so a refused browser login still counts.
        before_action :verify_browser_google_login

        def create
          result = OrganizationAccess::Identity::Google::SignIn.new.call(id_token: params.require(:id_token),
                                                                       nonce: params.require(:nonce))
          return render_google_failure(result.error, account: result.record) unless result.ok?

          sign_in(result.record, event: :authentication)
          request.reset_csrf_token
          render_api_success({ user: user_payload(result.record) })
        end

        private

        # Login CSRF: the same rule as Api::V1::SessionsController#verify_browser_login.
        def verify_browser_google_login
          return unless browser_request?
          return if cookie_write_verified?

          log_unverified_cookie_write("api.google_login_csrf_refused")
          render_csrf_refused
        end
      end
    end
  end
end
