module Api
  module V1
    module Auth
      # GET /api/v1/auth/csrf — the CSRF token of the caller's own browser
      # session, for a same-origin client (React Web) to send as X-CSRF-Token on
      # its writes and on the API login (P3-8). Public: the login itself needs it.
      # Read the token again after signing in — it rotates at sign-in (O-3).
      #
      # Safe to expose as JSON for the same reason the page's csrf-token meta tag
      # is: there is no CORS, so another site cannot read the response. Never
      # cached.
      class CsrfTokensController < BaseController
        standard_api_contract!

        skip_before_action :authenticate_user!
        skip_api_authorization_check :show,
                                     reason: "authentication flow: returns the caller's own session CSRF token; no record access"

        def show
          response.headers["Cache-Control"] = "no-store"
          render_api_success({ csrf_token: form_authenticity_token, header: "X-CSRF-Token", param: request_forgery_protection_token.to_s })
        end
      end
    end
  end
end
