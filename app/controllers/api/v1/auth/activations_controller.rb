module Api
  module V1
    module Auth
      # First-time activation with a one-time code (OTP §9.1, §13). Public
      # (no session yet); every answer before verification is the same whether
      # or not an eligible account exists. complete signs the user in with the
      # session cookie (D9; the cookie realm stays until token auth, T-7).
      class ActivationsController < BaseController
        standard_api_contract!
        include OtpResponses

        skip_before_action :authenticate_user!
        skip_api_authorization_check :create, :resend, :status, :verify, :complete,
                                     reason: "authentication flow: anonymous one-time-code account activation; no record access before the proof"

        otp_status_uncacheable!

        PURPOSE = OrganizationAccess::Identity::ActivationFlow::PURPOSE

        rate_limit to: 5, within: 15.minutes, only: :create, name: "api-activation-identifier",
                   by: :identifier_rate_limit_key, with: -> { render_rate_limited(retry_after: 15.minutes) },
                   store: Api::RateLimitStore
        rate_limit to: OrganizationAccess::Identity::Flags.ip_requests_per_hour, within: 1.hour, only: :create,
                   name: "api-activation-ip", with: -> { render_rate_limited(retry_after: 1.hour) },
                   store: Api::RateLimitStore
        rate_limit to: 30, within: 15.minutes, only: %i[verify resend complete], name: "api-activation-steps-ip",
                   with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore
        # Status polling (read-only) has its own budget, so it never eats the verify/resend one.
        rate_limit to: 60, within: 15.minutes, only: :status, name: "api-activation-status-ip",
                   with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore

        def create
          unless OrganizationAccess::Identity::Captcha.allow?(ip: request.remote_ip, identifier: params[:identifier].to_s,
                                                              captcha_token: params[:captcha_token])
            return render_otp_error(:captcha_required, retry_after: 3600)
          end

          result = flow.start(identifier: params.require(:identifier), channel: params[:channel].presence, locale: I18n.locale)
          result.ok? ? render_otp_handle(result.record, purpose: PURPOSE) : render_otp_failure(result)
        end

        def resend
          result = flow.resend(public_id: challenge_public_id(PURPOSE), channel: params[:channel].presence)
          result.ok? ? render_otp_handle(result.record, purpose: PURPOSE) : render_otp_failure(result)
        end

        # Read-only. Identical for real and unknown identifiers (decoys): delivery
        # progress is never disclosed and expires_at is account-independent.
        def status
          render_otp_status(flow.status(public_id: challenge_public_id(PURPOSE)), challenge_token: params[:challenge_token])
        end

        def verify
          result = flow.verify(public_id: challenge_public_id(PURPOSE), otp_code: params.require(:otp_code))
          if result.ok?
            render_api_success({ activation_token: result.record,
                                 expires_at: Verification::Policy::GRANT_LIFETIME.from_now.iso8601 })
          else
            render_otp_failure(result)
          end
        end

        def complete
          result = flow.complete(grant: params.require(:activation_token), password: params.require(:password),
                                 password_confirmation: params[:password_confirmation].to_s,
                                 ip_address: request.remote_ip)
          if result.ok?
            sign_in(result.record)
            render_api_success({ signed_in: true, user_id: result.record.id })
          elsif result.error == :password_invalid
            render_api_error(:validation_failed, details: result.record.map { |m| { field: "password", message: m } },
                                                 legacy_errors: result.record)
          else
            render_otp_failure(result)
          end
        end

        private

        def flow = OrganizationAccess::Identity::ActivationFlow.new

        def identifier_rate_limit_key
          typed = params[:identifier].to_s.strip.downcase
          typed = PhoneNumber.comparison_key(typed) || typed unless typed.include?("@")
          "#{request.remote_ip}:#{Digest::SHA256.hexdigest(typed)}"
        end
      end
    end
  end
end
