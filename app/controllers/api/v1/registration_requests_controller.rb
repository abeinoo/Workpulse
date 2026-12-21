module Api
  module V1
    # Anonymous self-registration through a business link (OTP §9.5, §13). The
    # registrant's names travel inside the signed challenge token between
    # start and verify (they are the registrant's own input; nothing secret).
    # The final answer is always 202 "submitted" (D7).
    class RegistrationRequestsController < BaseController
      standard_api_contract!
      include Api::V1::Auth::OtpResponses

      skip_before_action :authenticate_user!
      skip_api_authorization_check :create, :resend, :status, :verify,
                                   reason: "public self-registration: anonymous submission through a link capability; no record access"

      otp_status_uncacheable!

      PURPOSE = OrganizationAccess::Identity::RegistrationSubmission::PURPOSE

      rate_limit to: 5, within: 15.minutes, only: :create, name: "api-registration-identifier",
                 by: :identifier_rate_limit_key, with: -> { render_rate_limited(retry_after: 15.minutes) },
                 store: Api::RateLimitStore
      rate_limit to: OrganizationAccess::Identity::Flags.ip_requests_per_hour, within: 1.hour, only: :create,
                 name: "api-registration-ip", with: -> { render_rate_limited(retry_after: 1.hour) },
                 store: Api::RateLimitStore
      rate_limit to: 30, within: 15.minutes, only: %i[verify resend], name: "api-registration-steps-ip",
                 with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore
      # Status polling (read-only) has its own budget, so it never eats the verify/resend one.
      rate_limit to: 60, within: 15.minutes, only: :status, name: "api-registration-status-ip",
                 with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore

      def create
        link = BusinessRegistrationLink.resolve(params.require(:registration_token))
        return render_api_error(:not_found) if link.nil?
        identifier = params[:phone_number].presence || params[:email].presence || params[:identifier].to_s
        unless OrganizationAccess::Identity::Captcha.allow?(ip: request.remote_ip, identifier: identifier,
                                                            captcha_token: params[:captcha_token])
          return render_otp_error(:captcha_required, retry_after: 3600)
        end

        result = submission.start(link: link, first_name: params.require(:first_name), last_name: params.require(:last_name),
                                  identifier: identifier, channel: params[:channel].presence, locale: I18n.locale)
        return render_otp_failure(result) unless result.ok?

        handle = result.record
        token = registration_token_for(handle.public_id, link.id, params[:first_name], params[:last_name])
        render_api_success(otp_handle_payload(handle, challenge_token: token), status: :accepted)
      end

      def resend
        payload = registration_payload
        return render_otp_error(:not_found) if payload.nil?

        result = submission.resend(public_id: payload["public_id"], channel: params[:channel].presence)
        return render_otp_failure(result) unless result.ok?

        render_api_success(otp_handle_payload(result.record, challenge_token: params[:challenge_token]), status: :accepted)
      end

      # Read-only; the registration challenge token is the capability.
      def status
        payload = registration_payload
        return render_otp_error(:not_found) if payload.nil?

        render_otp_status(submission.status(public_id: payload["public_id"]), challenge_token: params[:challenge_token])
      end

      def verify
        payload = registration_payload
        link = payload && BusinessRegistrationLink.active.find_by(id: payload["link_id"])
        return render_otp_error(:not_found) if link.nil?

        result = submission.verify(link: link, public_id: payload["public_id"], otp_code: params.require(:otp_code),
                                   first_name: payload["first_name"], last_name: payload["last_name"],
                                   ip_address: request.remote_ip)
        result.ok? ? render_api_success({ status: "submitted" }, status: :accepted) : render_otp_failure(result)
      end

      private

      def submission = OrganizationAccess::Identity::RegistrationSubmission.new

      def verifier = Rails.application.message_verifier("otp_registration_challenge")

      def registration_token_for(public_id, link_id, first_name, last_name)
        verifier.generate({ "public_id" => public_id, "link_id" => link_id,
                            "first_name" => first_name.to_s.strip, "last_name" => last_name.to_s.strip },
                          purpose: "otp_challenge:#{PURPOSE}", expires_in: Verification::Policy::CHALLENGE_LIFETIME)
      end

      def registration_payload
        verifier.verified(params.require(:challenge_token).to_s, purpose: "otp_challenge:#{PURPOSE}")
      rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError
        nil
      end

      def identifier_rate_limit_key
        typed = (params[:phone_number].presence || params[:email].presence || params[:identifier]).to_s.strip.downcase
        typed = PhoneNumber.comparison_key(typed) || typed unless typed.include?("@")
        "#{request.remote_ip}:#{Digest::SHA256.hexdigest(typed)}"
      end
    end
  end
end
