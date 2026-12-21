module Api
  module V1
    module Me
      # Self-service contact change of the current user (OTP §9.4, §13; D12).
      class ContactChangesController < BaseController
        standard_api_contract!
        include Api::V1::Auth::OtpResponses

        skip_api_authorization_check :create, :resend, :status, :confirm,
                                     reason: "self-service: changes current_user's own login contact only (password + one-time code)"

        otp_status_uncacheable!

        PURPOSE = OrganizationAccess::Identity::ContactChange::PURPOSE

        rate_limit to: 5, within: 1.hour, only: %i[create resend], name: "api-contact-change-start",
                   by: -> { current_user.id }, with: -> { render_rate_limited(retry_after: 1.hour) },
                   store: Api::RateLimitStore
        rate_limit to: 20, within: 1.hour, only: :confirm, name: "api-contact-change-confirm",
                   by: -> { current_user.id }, with: -> { render_rate_limited(retry_after: 1.hour) },
                   store: Api::RateLimitStore
        # Status polling (read-only) has its own budget, so it never eats the verify/resend one.
        rate_limit to: 60, within: 15.minutes, only: :status, name: "api-contact-change-status",
                   by: -> { current_user.id }, with: -> { render_rate_limited(retry_after: 15.minutes) },
                   store: Api::RateLimitStore

        def create
          result = service.start(user: current_user, kind: params.require(:kind), new_value: params.require(:new_value),
                                 current_password: params.require(:current_password), channel: params[:channel].presence,
                                 locale: I18n.locale)
          result.ok? ? render_otp_handle(result.record, purpose: PURPOSE) : render_contact_change_failure(result)
        end

        def resend
          result = service.resend(user: current_user, public_id: challenge_public_id(PURPOSE), channel: params[:channel].presence)
          result.ok? ? render_otp_handle(result.record, purpose: PURPOSE) : render_otp_failure(result)
        end

        # Read-only; only the current user's own challenge.
        def status
          result = service.status(user: current_user, public_id: challenge_public_id(PURPOSE))
          render_otp_status(result, challenge_token: params[:challenge_token])
        end

        def confirm
          result = service.confirm(user: current_user, public_id: challenge_public_id(PURPOSE), otp_code: params.require(:otp_code))
          result.ok? ? render_api_success({ kind: result.record, status: "verified" }) : render_contact_change_failure(result)
        end

        private

        def service = OrganizationAccess::Identity::ContactChange.new

        def render_contact_change_failure(result)
          return render_otp_failure(result) unless result.error == :change_refused

          render_api_error(:business_rule_violation, message: I18n.t("profile.contact_change.errors.change_refused"),
                                                     details: [ { code: "otp.change_refused" } ])
        end
      end
    end
  end
end
