module Api
  module V1
    module Auth
      # Account invitation activation (owner-approved 2026-12-27;
      # docs/architecture/account_invitations.md). Public: the caller holds an
      # invitation token from an administrator's link (3asb /activate?invitation=…)
      # and proves the email stored on the account. Every eligibility and
      # verification decision is OrganizationAccess::Identity::InvitationActivation's.
      #
      #   POST /api/v1/auth/invitation/open              — invitation_token → what the page may show
      #   POST /api/v1/auth/invitation/email_code        — invitation_token → 202 challenge (stored email only)
      #   POST /api/v1/auth/invitation/email_code/resend — invitation_token + challenge_token → 202 challenge
      #   POST /api/v1/auth/invitation/email_code/verify — invitation_token + challenge_token + otp_code → activation_token
      #   POST /api/v1/auth/invitation/google            — invitation_token + id_token + nonce → activation_token
      #   POST /api/v1/auth/invitation/activate          — invitation_token + activation_token → activated, then signed in
      #                                                    (cookie session, as POST /api/v1/auth/login)
      #
      # Tokens travel only in JSON bodies (never in a URL), are filtered from
      # the logs (:token) and never echoed. Every invitation problem is one
      # answer: 422 invitation.invalid. Responses are never cached.
      class InvitationsController < BaseController
        standard_api_contract!
        include OtpResponses
        include LoginPayload

        CHALLENGE_PURPOSE = "account_invitation".freeze

        skip_before_action :authenticate_user!
        skip_api_authorization_check :open, :start_email_code, :resend_email_code, :verify_email_code, :verify_google, :activate,
                                     reason: "authentication flow: account invitation activation; the invitation token and a proven stored contact decide, no record access"

        after_action -> { response.headers["Cache-Control"] = "no-store"; response.headers["Pragma"] = "no-cache" }

        rate_limit to: 30, within: 15.minutes, only: :open, name: "invitation-open-ip",
                   with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore
        rate_limit to: 5, within: 15.minutes, only: :start_email_code, name: "invitation-email-start",
                   by: -> { "#{request.remote_ip}:#{invitation_key}" },
                   with: -> { render_rate_limited(retry_after: 15.minutes) }, store: Api::RateLimitStore
        rate_limit to: 30, within: 15.minutes,
                   only: %i[start_email_code resend_email_code verify_email_code verify_google activate],
                   name: "invitation-steps-ip", with: -> { render_rate_limited(retry_after: 15.minutes) },
                   store: Api::RateLimitStore

        # Login CSRF for browsers, as POST /api/v1/auth/login (after the rate limits).
        before_action :verify_browser_login, only: :activate

        FAILURES = {
          invalid:            [ :business_rule_violation, "invitation.invalid" ],
          method_unavailable: [ :business_rule_violation, "invitation.method_unavailable" ],
          google_invalid:     [ :unauthenticated,         "invitation.google_invalid" ],
          google_mismatch:    [ :business_rule_violation, "invitation.google_mismatch" ],
          google_unavailable: [ :service_unavailable,     "invitation.google_unavailable" ],
          activation_failed:  [ :business_rule_violation, "invitation.activation_failed" ]
        }.freeze

        def open
          result = flow.open(token: invitation_token)
          return render_invitation_failure(result) unless result.ok?

          preview = result.record
          render_api_success({ invitation: {
            business_name: preview.business_name, first_name: preview.first_name,
            expires_at: preview.expires_at.iso8601, email_hint: preview.email_hint, phone_hint: preview.phone_hint,
            methods: preview.methods, phone_verification: preview.phone_verification,
            contact_verified: preview.contact_verified
          } })
        end

        def start_email_code
          result = flow.start_email_code(token: invitation_token, locale: I18n.locale)
          result.ok? ? render_otp_handle(result.record, purpose: CHALLENGE_PURPOSE) : render_invitation_failure(result)
        end

        def resend_email_code
          result = flow.resend_email_code(token: invitation_token, public_id: challenge_id)
          result.ok? ? render_otp_handle(result.record, purpose: CHALLENGE_PURPOSE) : render_invitation_failure(result)
        end

        def verify_email_code
          result = flow.verify_email_code(token: invitation_token, public_id: challenge_id,
                                          otp_code: params.require(:otp_code))
          result.ok? ? render_grant(result.record) : render_invitation_failure(result)
        end

        def verify_google
          result = flow.verify_google(token: invitation_token, id_token: params.require(:id_token).to_s,
                                      nonce: params.require(:nonce).to_s)
          result.ok? ? render_grant(result.record) : render_invitation_failure(result)
        end

        # Activation, then sign-in: a separate step that issues a session only
        # when the activated account may sign in by the ordinary rules
        # (SignInEligibility — the same as an email one-time-code sign-in).
        def activate
          result = flow.activate(token: invitation_token, grant: params.require(:activation_token).to_s,
                                 ip_address: request.remote_ip)
          return render_invitation_failure(result) unless result.ok?

          user = result.record
          signed_in = OrganizationAccess::Identity::SignInEligibility.outcome(user) == :eligible
          if signed_in
            sign_in(user, event: :authentication)
            request.reset_csrf_token
          end
          render_api_success({ activated: true, signed_in: signed_in, user: signed_in ? user_payload(user) : nil })
        end

        private

        def flow = OrganizationAccess::Identity::InvitationActivation.new

        def invitation_token = params.require(:invitation_token).to_s

        # A challenge token from another flow (or a forged one) resolves to nil.
        def challenge_id = OrganizationAccess::Identity::ChallengeToken.resolve(params.require(:challenge_token), purpose: CHALLENGE_PURPOSE)

        def render_grant(grant)
          render_api_success({ activation_token: grant.token, expires_at: grant.expires_at.iso8601,
                               verification_method: grant.verification_method })
        end

        def render_invitation_failure(result)
          return render_otp_failure(result) unless FAILURES.key?(result.error)

          code, detail = FAILURES.fetch(result.error)
          response.set_header("Retry-After", "30") if result.error == :google_unavailable
          render_api_error(code, message: I18n.t("account_invitations.errors.#{result.error}"), details: [ { code: detail } ])
        end

        # Rate-limit key: the invitation, digested (no token in cache keys).
        def invitation_key = AccountInvitation.digest(:token, params[:invitation_token].to_s).to_s.first(32)

        def verify_browser_login
          return unless browser_request?
          return if cookie_write_verified?

          log_unverified_cookie_write("api.invitation_activation_csrf_refused")
          render_csrf_refused
        end
      end
    end
  end
end
