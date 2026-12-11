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
    #
    # No business logic belongs here.
    class BaseController < ApplicationController
      include ApiResponder
      include Api::StandardResponses
      include Api::ErrorHandling
      include Api::Pagination
      include Api::RequestContext
      include Api::AuthorizationEnforcement

      skip_before_action :verify_authenticity_token
      # Token realm (PR #223, T-1…T-7): a `Authorization: Bearer wpa_…` access
      # token authenticates the request for this request only (nothing is
      # written to the cookie session). It runs first and wins over a cookie on
      # the same request; an invalid Bearer token NEVER falls back to the cookie
      # — the request is answered 401. Requests without a Bearer token use the
      # existing cookie session unchanged (T-7).
      prepend_before_action :authenticate_api_token
      before_action :authenticate_user!

      private

      def authenticate_api_token
        token = bearer_access_token
        return if token.nil?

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

      def require_manager!
        render_unauthorized unless current_user.can?(:manage_employees) || current_user.can?(:view_employees)
      end
    end
  end
end
