module Api
  module V1
    # GET /api/v1/me — the signed-in user's own context (Api::V1::MeSerializer).
    # Standard contract. Works for a cookie session, a Bearer access token and
    # the phone sign-in cookie; the response says which.
    class MeController < BaseController
      standard_api_contract!

      skip_api_authorization_check :show,
                                   reason: "self-service: returns only current_user's own context and permissions"

      def show
        response.headers["Cache-Control"] = "no-store"
        render_api_success(MeSerializer.one(current_user, request_locale: I18n.locale,
                                                          api_session: current_api_session,
                                                          credential_source: credential_source))
      end
    end
  end
end
