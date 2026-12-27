module Api
  module V1
    module Auth
      # RETIRED 2026-12-27 (owner decision): first-time activation with a
      # one-time code to any stored contact, completed by choosing a password.
      # It is replaced by account invitations (Api::V1::Auth::InvitationsController;
      # docs/architecture/account_invitations.md). Every action answers 404,
      # like a flow that is switched off, before reading any parameter.
      class ActivationsController < BaseController
        standard_api_contract!

        skip_before_action :authenticate_user!
        skip_api_authorization_check :create, :resend, :status, :verify, :complete,
                                     reason: "retired authentication flow: answers 404 without reading the request; no record access"

        before_action -> { response.headers["Cache-Control"] = "no-store" }
        before_action -> { render_api_error(:not_found) }

        def create; end
        def resend; end
        def status; end
        def verify; end
        def complete; end
      end
    end
  end
end
