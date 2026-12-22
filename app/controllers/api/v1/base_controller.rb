module Api
  module V1
    # Base for staff-facing /api/v1 endpoints (see docs/api/conventions.md).
    #
    # Authentication is the existing Devise session (the same one the Rails web
    # app uses — see docs/api/authentication.md); authorization is Pundit with
    # the existing policies. This class only wires shared API plumbing:
    #
    # * ApiResponder           — legacy envelope helpers (render_success/render_error)
    # * Api::StandardResponses — standard envelope helpers (render_api_success/…)
    # * Api::ErrorHandling     — legacy by default; `standard_api_contract!` opts in
    # * Api::Pagination        — paginate / paginate_if_requested
    # * Api::RequestContext    — request_id + actor ids for structured request logs
    # * Api::AuthorizationEnforcement — fail-closed check that every 2xx action
    #                            went through Pundit (or is an explicit,
    #                            reasoned exemption)
    # * Api::PhoneCookieRealm  — the phone sign-in cookie: its own identity and
    #                            CSRF rules, never the HTML session
    #
    # No business logic belongs here.
    class BaseController < ApplicationController
      include ApiResponder
      include Api::StandardResponses
      include Api::ErrorHandling
      include Api::Pagination
      include Api::RequestContext
      include Api::AuthorizationEnforcement
      include Api::PhoneCookieRealm

      skip_before_action :verify_authenticity_token
      # Token realm (PR #223, T-1…T-7): a `Authorization: Bearer wpa_…` access
      # token authenticates the request for this request only (nothing is
      # written to the cookie session). It runs first and wins over a cookie on
      # the same request; an invalid Bearer token NEVER falls back to the cookie
      # — the request is answered 401. Requests without a Bearer token use the
      # existing cookie session unchanged (T-7).
      prepend_before_action :authenticate_api_token
      before_action :authenticate_user!
      # Rails' own check is skipped above because Bearer-token and native
      # cookie clients carry no page token; this one applies it where CSRF is
      # possible: a cookie-authenticated write sent by a browser.
      before_action :verify_browser_cookie_write

      private

      # A cookie-authenticated write (anything but GET/HEAD) needs the
      # session's CSRF token (X-CSRF-Token header or authenticity_token param)
      # when a browser sends it, or it is refused with 403 before the action
      # runs. A browser is recognised by the headers every browser sends on a
      # write and a native HTTP client does not (Origin, Sec-Fetch-*); outdated
      # browsers that might omit them are already refused by allow_browser.
      #
      # The phone sign-in cookie has stricter rules of its own (PhoneCookieRealm).
      #
      # Not checked: Bearer-token requests (no cookie, so no CSRF), requests
      # without a signed-in cookie session, and reads. A native cookie client's
      # write without a token is still accepted and logged (token design T6:
      # browser enforcement first, all cookie writes once the mobile app has
      # moved to tokens).
      def verify_browser_cookie_write
        # The method as sent (request.method), not as rewritten by a `_method`
        # override, so a POST overridden to GET is still checked as a write.
        return if %w[GET HEAD].include?(request.method)
        return unless credential_source == "devise_cookie"
        return if cookie_write_verified?

        if browser_request?
          log_unverified_cookie_write("api.csrf_refused")
          render_csrf_refused
        else
          log_unverified_cookie_write("api.cookie_write_without_csrf")
        end
      end

      def cookie_write_verified?
        return true unless protect_against_forgery?

        origin_valid = begin
          valid_request_origin?
        rescue ActionController::InvalidAuthenticityToken
          false
        end
        origin_valid && any_authenticity_token_valid?
      end

      def browser_request?
        %w[Origin Sec-Fetch-Site Sec-Fetch-Mode].any? { |header| request.headers[header].present? }
      end

      def log_unverified_cookie_write(event)
        Rails.logger.warn({ event: event, controller: controller_path, action: action_name,
                            user_id: current_user&.id, request_id: request.request_id }.to_json)
      end

      def render_csrf_refused
        message = I18n.t("api.errors.csrf_refused")
        return render_api_error(:forbidden, message: message) if standard_api_contract?

        render_error(message, status: :forbidden)
      end

      def authenticate_api_token
        token = bearer_access_token
        return if token.nil? || phone_realm? # a phone-realm request never uses a Bearer token

        return render_invalid_api_token unless OrganizationAccess::ApiTokens.enabled?

        result = OrganizationAccess::ApiTokens::Authenticator.call(token: token, ip: request.remote_ip)
        return render_invalid_api_token if result.nil?

        request.env["warden"].set_user(result.user, scope: :user, store: false)
        request.env["workpulse.api_session"] = result.session
        observe_session_request_rate(result.session)
      end

      def bearer_access_token
        header = request.authorization.to_s
        return nil unless header.start_with?("Bearer ")

        value = header.delete_prefix("Bearer ").strip
        value.start_with?(OrganizationAccess::ApiTokens::ACCESS_PREFIX) ? value : nil
      end

      def render_invalid_api_token
        response.set_header("WWW-Authenticate", 'Bearer error="invalid_token"')
        return render_api_error(:unauthenticated) if standard_api_contract?

        render json: { error: I18n.t("devise.failure.unauthenticated") }, status: :unauthorized
      end

      # T-5: 600 requests / minute per session, observe-only (log, no 429).
      def observe_session_request_rate(session)
        count = Api::RateLimitStore.increment("api-session-rate:#{session.public_id}", 1, expires_in: 1.minute)
        return unless count && count > OrganizationAccess::ApiTokens::REQUESTS_PER_MINUTE

        Rails.logger.warn({ event: "api.session_rate_exceeded", api_session_id: session.public_id,
                            count: count, request_id: request.request_id }.to_json)
      end

      def current_api_session = request.env["workpulse.api_session"]

      def current_business
        current_user&.business
      end
    end
  end
end
