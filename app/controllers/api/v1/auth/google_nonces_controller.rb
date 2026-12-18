module Api
  module V1
    module Auth
      # POST /api/v1/auth/google/nonce — a single-use OIDC nonce (10 minutes) to
      # pass to Google before signing in or linking (docs/architecture/google_sign_in.md §10.1).
      # purpose=sign_in is public; purpose=link needs a signed-in user and is
      # bound to that user.
      class GoogleNoncesController < BaseController
        standard_api_contract!
        include GoogleResponses

        skip_before_action :authenticate_user!
        skip_api_authorization_check :create,
                                     reason: "authentication flow: issues a single-use Google Sign-In nonce; no record access"

        rate_limit to: 30, within: 15.minutes, only: :create, name: "google-nonce-ip",
                   by: :google_ip_key, with: -> { render_rate_limited(retry_after: 15.minutes) },
                   store: Api::RateLimitStore

        PURPOSES = %w[sign_in link].freeze

        def create
          purpose = params.require(:purpose).to_s
          unless PURPOSES.include?(purpose)
            return render_api_error(:bad_request, details: [ { field: "purpose", code: "inclusion" } ])
          end
          return render_api_error(:unauthenticated) if purpose == "link" && !user_signed_in?

          issued = OrganizationAccess::Identity::Google::Nonces.issue!(purpose: purpose,
                                                                       user: purpose == "link" ? current_user : nil)
          render_api_success({ nonce: issued.nonce, purpose: purpose, expires_at: issued.expires_at.iso8601 },
                             status: :created)
        end
      end
    end
  end
end
