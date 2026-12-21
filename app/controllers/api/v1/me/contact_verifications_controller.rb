module Api
  module V1
    module Me
      # Signed-in verification of the current user's stored phone or email
      # (OTP §9.3, §13). Standard envelope.
      class ContactVerificationsController < BaseController
        standard_api_contract!
        include Api::V1::Auth::OtpResponses

        skip_api_authorization_check :create, :resend, :status, :confirm,
                                     reason: "self-service: verifies current_user's own stored contact only; no record access"

        otp_status_uncacheable!

        PURPOSE = OrganizationAccess::Identity::ContactVerification::PURPOSE

        rate_limit to: 10, within: 1.hour, only: %i[create resend], name: "api-contact-verification-start",
                   by: -> { current_user.id }, with: -> { render_rate_limited(retry_after: 1.hour) },
                   store: Api::RateLimitStore
        rate_limit to: 20, within: 1.hour, only: :confirm, name: "api-contact-verification-confirm",
                   by: -> { current_user.id }, with: -> { render_rate_limited(retry_after: 1.hour) },
                   store: Api::RateLimitStore
        # Status polling (read-only) has its own budget, so it never eats the verify/resend one.
        rate_limit to: 60, within: 15.minutes, only: :status, name: "api-contact-verification-status",
                   by: -> { current_user.id }, with: -> { render_rate_limited(retry_after: 15.minutes) },
                   store: Api::RateLimitStore

        def create
          result = OrganizationAccess::Identity::ContactVerification.start(
            user: current_user, kind: params.require(:kind), channel: params[:channel].presence, locale: I18n.locale
          )
          result.ok? ? render_otp_handle(result.record, purpose: PURPOSE) : render_otp_failure(result)
        end

        def resend
          result = OrganizationAccess::Identity::ContactVerification.resend(
            user: current_user, public_id: challenge_public_id(PURPOSE), channel: params[:channel].presence
          )
          result.ok? ? render_otp_handle(result.record, purpose: PURPOSE) : render_otp_failure(result)
        end

        # Read-only; only the current user's own challenge.
        def status
          result = OrganizationAccess::Identity::ContactVerification.status(user: current_user,
                                                                            public_id: challenge_public_id(PURPOSE))
          render_otp_status(result, challenge_token: params[:challenge_token])
        end

        def confirm
          result = OrganizationAccess::Identity::ContactVerification.confirm(
            user: current_user, public_id: challenge_public_id(PURPOSE), otp_code: params.require(:otp_code)
          )
          if result.ok?
            render_api_success({ kind: result.record, status: "verified" })
          else
            render_otp_failure(result)
          end
        end
      end
    end
  end
end
