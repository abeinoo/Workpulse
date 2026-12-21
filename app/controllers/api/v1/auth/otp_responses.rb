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

        class_methods do
          # Every response of the read-only `status` action is never cached —
          # success, OTP error, bad or missing token, 401 and 429 alike:
          # expires_at changes when a fallback replaces the code. Prepended, so
          # it runs before authentication and the rate limits.
          def otp_status_uncacheable!
            prepend_before_action(only: :status) { response.headers["Cache-Control"] = "no-store" }
          end
        end

        private

        def render_otp_error(error, retry_after: nil) = render_otp_failure(Failure.new(error: error, retry_after: retry_after))

        def render_otp_handle(handle, purpose:, status: :accepted)
          token = OrganizationAccess::Identity::ChallengeToken.generate(handle.public_id, purpose: purpose)
          render_api_success(otp_handle_payload(handle, challenge_token: token), status: status)
        end

        # Read-only status of a challenge (the `status` actions). 200 with the
        # same data as a start or resend, carrying back the caller's own token
        # (none is minted, nothing is extended); errors as every OTP step.
        # Never cached (otp_status_uncacheable!).
        def render_otp_status(result, challenge_token:)
          return render_otp_failure(result) unless result.ok?

          render_api_success(otp_handle_payload(result.record, challenge_token: challenge_token), status: :ok)
        end

        # delivery_state / delivery_channel: progress of the current code
        # (queued | submitted | delivered | failed; the channel actually used,
        # SMS after a WhatsApp fallback). Anonymous flows (activation) always
        # answer "queued" and the started channel, for real and decoy alike.
        def otp_handle_payload(handle, challenge_token:)
          {
            challenge_token:     challenge_token,
            channel:             handle.channel,
            delivery_channel:    handle.delivery_channel,
            delivery_state:      handle.delivery_state,
            destination_hint:    handle.destination_hint,
            expires_at:          handle.expires_at&.iso8601,
            resend_available_at: handle.resend_available_at&.iso8601,
            resends_remaining:   handle.resends_remaining
          }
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
