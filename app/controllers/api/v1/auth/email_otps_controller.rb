module Api
  module V1
    module Auth
      # Passwordless sign-in with a one-time code sent to an email address
      # (owner-approved 2026-12-19; docs/architecture/authentication_modernization.md §4, §7).
      #
      #   POST /api/v1/auth/email_otp          — email → 202 challenge (same answer for every address)
      #   POST /api/v1/auth/email_otp/resend   — challenge_token → 202 challenge
      #   POST /api/v1/auth/email_otp/session  — challenge_token + otp_code → cookie session (as /auth/login)
      #   POST /api/v1/auth/email_otp/tokens   — challenge_token + otp_code (+ device) → API tokens (as /auth/tokens)
      #
      # 404 while email sign-in is off (config/authentication.yml), and the
      # tokens endpoint also while API tokens are off. A valid code for an
      # address without an eligible account answers an `auth.<outcome>`
      # (AccountOutcomes) and issues nothing. No code, nonce or address is
      # logged; responses are never cached.
      class EmailOtpsController < BaseController
        standard_api_contract!
        include OtpResponses
        include AccountOutcomes
        include LoginPayload
        include TokenResponse

        PURPOSE = OrganizationAccess::Identity::EmailSignIn::PURPOSE

        before_action -> { render_api_error(:not_found) unless OrganizationAccess::Identity::SignInMethods.email_otp_enabled? }
        before_action -> { render_api_error(:not_found) unless OrganizationAccess::ApiTokens.enabled? }, only: :create_tokens
        after_action -> { response.headers["Cache-Control"] = "no-store"; response.headers["Pragma"] = "no-cache" }

        skip_before_action :authenticate_user!
        skip_api_authorization_check :create, :resend, :create_session, :create_tokens,
                                     reason: "authentication flow: anonymous email one-time-code sign-in; no record access before the proof"

        # Starts: per IP + mailbox, per mailbox from any IP (one inbox attacked
        # from many addresses; "+tag" / Gmail-dot variants share it), and a
        # volumetric ceiling per IP. The silent per-destination delivery caps
        # (5 / hour, 10 / day) and the CAPTCHA thresholds apply as well.
        rate_limit to: 5, within: 15.minutes, only: :create, name: "email-otp-ip-mailbox",
                   by: -> { "#{request.remote_ip}:#{mailbox_digest}" },
                   with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore
        rate_limit to: 10, within: 1.hour, only: :create, name: "email-otp-mailbox",
                   by: -> { mailbox_digest },
                   with: -> { render_rate_limited(retry_after: 1.hour) }, store: Api::RateLimitStore
        rate_limit to: OrganizationAccess::Identity::Flags.ip_requests_per_hour, within: 1.hour, only: :create,
                   name: "email-otp-ip", with: -> { render_rate_limited(retry_after: 1.hour) },
                   store: Api::RateLimitStore
        # Steps: per IP (each challenge also locks after 5 wrong codes).
        rate_limit to: 30, within: 15.minutes, only: %i[resend create_session create_tokens], name: "email-otp-steps-ip",
                   with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore

        # Login CSRF for browsers, as POST /api/v1/auth/login (after the rate limits).
        before_action :verify_browser_login, only: :create_session

        def create
          email = params.require(:email).to_s
          unless OrganizationAccess::Identity::Captcha.allow?(ip: request.remote_ip, identifier: email,
                                                              captcha_token: params[:captcha_token])
            return render_otp_error(:captcha_required, retry_after: 3600)
          end

          result = flow.start(email: email, locale: I18n.locale)
          result.ok? ? render_otp_handle(result.record, purpose: PURPOSE) : render_otp_failure(result)
        end

        def resend
          result = flow.resend(public_id: challenge_public_id(PURPOSE))
          result.ok? ? render_otp_handle(result.record, purpose: PURPOSE) : render_otp_failure(result)
        end

        def create_session
          user = verified_user
          return if user.nil?

          sign_in(user, event: :authentication)
          request.reset_csrf_token
          render_api_success({ user: user_payload(user) })
        end

        def create_tokens
          user = verified_user
          issue_api_tokens(user) if user
        end

        private

        def flow = OrganizationAccess::Identity::EmailSignIn.new

        # The account a valid code proves, or nil after rendering the refusal.
        def verified_user
          result = flow.verify(public_id: challenge_public_id(PURPOSE), otp_code: params.require(:otp_code))
          return result.record if result.ok?

          if account_outcome?(result.error)
            render_account_outcome(result.error, account: result.record)
          else
            render_otp_failure(result)
          end
          nil
        end

        def verify_browser_login
          return unless browser_request?
          return if cookie_write_verified?

          log_unverified_cookie_write("api.email_otp_login_csrf_refused")
          render_csrf_refused
        end

        def mailbox_digest = OrganizationAccess::Identity::MailboxKey.digest(params[:email])
      end
    end
  end
end
