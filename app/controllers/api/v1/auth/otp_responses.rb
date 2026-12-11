module Api
  module V1
    module Auth
      # Standard-envelope rendering of OTP outcomes for the API (OTP §13).
      # Challenges travel as signed, purpose-scoped challenge tokens; the
      # response never contains a code. Error details carry a stable
      # `otp.<reason>` code; resend cooldowns answer 429 with Retry-After.
      module OtpResponses
        extend ActiveSupport::Concern

        Failure = Data.define(:error, :retry_after)

        private

        def render_otp_error(error, retry_after: nil) = render_otp_failure(Failure.new(error: error, retry_after: retry_after))

        def render_otp_handle(handle, purpose:, status: :accepted)
          render_api_success({
            challenge_token:     OrganizationAccess::Identity::ChallengeToken.generate(handle.public_id, purpose: purpose),
            channel:             handle.channel,
            destination_hint:    handle.destination_hint,
            expires_at:          handle.expires_at&.iso8601,
            resend_available_at: handle.resend_available_at&.iso8601,
            resends_remaining:   handle.resends_remaining
          }, status: status)
        end

        def render_otp_failure(result)
          if result.error == :cooldown || result.error == :rate_limited || result.error == :captcha_required
            response.set_header("Retry-After", result.retry_after.to_i.to_s) if result.retry_after
            return render_api_error(:rate_limited, message: otp_message(result),
                                                   details: [ { code: "otp.#{result.error}" } ])
          end

          render_api_error(:business_rule_violation, message: otp_message(result),
                                                      details: [ { code: "otp.#{result.error}" } ])
        end

        # grant_invalid / password_invalid come from the activation and
        # recovery completion steps.
        def otp_message(result)
          I18n.t("otp.errors.#{result.error}", seconds: result.retry_after, default: I18n.t("otp.errors.invalid"))
        end

        def challenge_public_id(purpose)
          OrganizationAccess::Identity::ChallengeToken.resolve(params.require(:challenge_token), purpose: purpose)
        end
      end
    end
  end
end
