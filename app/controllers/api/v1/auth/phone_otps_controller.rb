module Api
  module V1
    module Auth
      # Passwordless sign-in with a one-time code sent to a phone number, for the
      # API only (docs/architecture/phone_otp_sign_in.md §4).
      #
      #   POST   /api/v1/auth/phone_otp          — phone → 202 challenge (same answer for every number)
      #   POST   /api/v1/auth/phone_otp/resend   — challenge_token → 202 challenge
      #   POST   /api/v1/auth/phone_otp/session  — code → API-only browser session (phone cookie)
      #   GET    /api/v1/auth/phone_otp/csrf     — the CSRF token of that session
      #   DELETE /api/v1/auth/phone_otp/session  — ends that session only
      #   POST   /api/v1/auth/phone_otp/tokens   — code → API tokens (as /auth/tokens)
      #
      # It never creates a Devise session: HTML pages stay signed out. Origin,
      # CSRF, the cookie and `no-store` are handled by Api::PhoneCookieRealm.
      # 404 while phone sign-in is offered nowhere. Before a valid code nothing
      # tells whether a number has an account; there is no status endpoint on
      # purpose. After a valid code that signs nobody in, the account outcome of
      # the proven number is answered as for email (AccountOutcomes: 422
      # auth.no_account with join / create workspace next steps, …; §4.5,
      # owner decision 2026-12-22).
      class PhoneOtpsController < BaseController
        standard_api_contract!
        include OtpResponses
        include AccountOutcomes
        include LoginPayload
        include TokenResponse

        PURPOSE = OrganizationAccess::Identity::PhoneSignIn::TOKEN_PURPOSE

        before_action -> { render_api_error(:not_found) unless OrganizationAccess::Identity::Flags.phone_sign_in_offered? },
                      only: %i[create resend create_session create_tokens]
        before_action -> { render_api_error(:not_found) unless OrganizationAccess::ApiTokens.enabled? }, only: :create_tokens

        skip_before_action :authenticate_user!
        skip_api_authorization_check :create, :resend, :create_session, :create_tokens,
                                     reason: "authentication flow: anonymous phone one-time-code sign-in; no record access before the proof"
        skip_api_authorization_check :csrf, :destroy_session,
                                     reason: "self-service: the caller's own phone session only"

        # The email sign-in limits (Q8), keyed by the IP and the typed number,
        # never by an account.
        rate_limit to: 5, within: 15.minutes, only: :create, name: "phone-otp-ip-number",
                   by: -> { "#{request.remote_ip}:#{number_digest}" },
                   with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore
        rate_limit to: 10, within: 1.hour, only: :create, name: "phone-otp-number",
                   by: -> { number_digest },
                   with: -> { render_rate_limited(retry_after: 1.hour) }, store: Api::RateLimitStore
        rate_limit to: OrganizationAccess::Identity::Flags.ip_requests_per_hour, within: 1.hour, only: :create,
                   name: "phone-otp-ip", with: -> { render_rate_limited(retry_after: 1.hour) },
                   store: Api::RateLimitStore
        rate_limit to: 30, within: 15.minutes, only: %i[resend create_session create_tokens], name: "phone-otp-steps-ip",
                   with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore

        def create
          phone = params.require(:phone).to_s
          unless OrganizationAccess::Identity::Captcha.allow?(ip: request.remote_ip, identifier: limit_identifier,
                                                              captcha_token: params[:captcha_token])
            return render_otp_error(:captcha_required, retry_after: 3600)
          end

          render_challenge flow.start(phone: phone, channel: params[:channel], locale: I18n.locale)
        end

        def resend
          render_challenge flow.resend(public_id: challenge_public_id(PURPOSE), channel: params[:channel])
        end

        def create_session
          signed_in = verify do |user, generations|
            OrganizationAccess::ApiTokens::CookieIssuer.new.call(user: user, generations: generations, ip: request.remote_ip,
                                                                 replaces: phone_credential)
          end
          return if signed_in.nil?

          credential = signed_in.issued.credential
          store_phone_cookie(credential)
          render_api_success({ user: user_payload(signed_in.user), csrf_token: csrf_token_for(credential) })
        end

        def create_tokens
          signed_in = verify do |user, generations|
            OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: device_params, ip: request.remote_ip,
                                                           generations: generations)
          end
          return if signed_in.nil?

          render_api_success(token_body(signed_in.issued).merge(user: user_payload(signed_in.user)), status: :created)
        end

        def csrf = render_api_success({ csrf_token: csrf_token_for(phone_credential) })

        def destroy_session
          session = phone_principal&.session
          if session
            OrganizationAccess::ApiTokens::Revoker.revoke!(session: session, reason: :logout, actor: current_user)
          end
          clear_phone_cookie
          render_api_success({ ended: session && "phone_api_session" })
        end

        private

        def flow = OrganizationAccess::Identity::PhoneSignIn.new

        # What a valid code signed in, or nil after rendering the refusal.
        def verify(&issue)
          result = flow.verify(public_id: challenge_public_id(PURPOSE), otp_code: params.require(:otp_code), &issue)
          return result.record if result.ok?

          if account_outcome?(result.error)
            render_account_outcome(result.error, account: result.record)
          else
            render_otp_failure(result)
          end
          nil
        end

        def render_challenge(result)
          result.ok? ? render_otp_handle(result.record, purpose: PURPOSE) : render_otp_failure(result)
        end

        def csrf_token_for(credential) = OrganizationAccess::ApiTokens.phone_csrf_token(credential)

        def number_digest
          identity = OrganizationAccess::Identity
          identity::Captcha.digest(identity::AnonymousChallenge.lookup_key(limit_identifier))
        end

        # Rate limits and the CAPTCHA count one number once, whatever E.164
        # spelling was typed ("+2001…" and "+201…" are one number); anything
        # that is not a number is counted as typed (it is refused anyway).
        def limit_identifier
          @limit_identifier ||= OrganizationAccess::Identity::PhoneSignIn.canonical(params[:phone]) || params[:phone].to_s
        end
      end
    end
  end
end
