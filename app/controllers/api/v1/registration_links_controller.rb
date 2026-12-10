module Api
  module V1
    # Resolves a registration link token to the business display name only
    # (OTP §13). Public; a revoked or unknown token answers 404 generically.
    class RegistrationLinksController < BaseController
      standard_api_contract!
      skip_before_action :authenticate_user!
      skip_api_authorization_check :resolve,
                                   reason: "public self-registration: resolves a link capability to its business display name only"

      rate_limit to: 30, within: 15.minutes, only: :resolve, name: "api-registration-link-ip",
                 with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore

      def resolve
        link = BusinessRegistrationLink.resolve(params.require(:registration_token))
        return render_api_error(:not_found) if link.nil?

        render_api_success({ business_name: link.business.name,
                             available: OrganizationAccess::Identity::RegistrationSubmission.available?(link.business) })
      end
    end
  end
end
