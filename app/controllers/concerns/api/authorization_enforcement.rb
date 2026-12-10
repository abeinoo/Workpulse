module Api
  # Authorization safety net for the staff API realm (docs/api/conventions.md
  # → "Authorization & tenant isolation").
  #
  # ApplicationController has no `verify_authorized` hook, so a forgotten
  # `authorize` / `policy_scope` used to fail open. Every Api::V1::BaseController
  # action that answers 2xx must now have gone through the existing Pundit
  # policies:
  #
  # * GET / HEAD           — `authorize` or `policy_scope` (a scope IS the
  #                          authorization of a collection read);
  # * any other method     — `authorize` (a write is never covered by a scope
  #                          a before_action happened to use for loading).
  #
  # An action that neither authorizes nor is exempted fails closed: the rendered
  # body is discarded, the client gets `500 internal_error` and the miss is
  # reported through Rails.error. Error responses (4xx/5xx) are not checked —
  # they carry no record data, and a 404 raised by a scoped `find` before
  # `authorize` must stay a 404.
  #
  # Actions protected by something other than a policy (authentication flows,
  # `current_user`-only self-service) are exempted explicitly, with a reason:
  #
  #   skip_api_authorization_check :check_in, :today, reason: "self-service: current_user's own record only"
  #
  # The exemptions are pinned by spec/requests/api/v1/authorization_enforcement_spec.rb,
  # so a new one is a reviewed change. This concern adds no permission logic —
  # policies stay the single source of authorization truth.
  module AuthorizationEnforcement
    extend ActiveSupport::Concern

    # Raised (and reported, never rendered) when a successful API action
    # performed no Pundit authorization.
    class AuthorizationNotVerified < StandardError; end

    READ_METHODS = %w[GET HEAD].freeze

    included do
      class_attribute :api_authorization_exemptions, default: {}.freeze, instance_writer: false

      after_action :verify_api_authorization
    end

    class_methods do
      def skip_api_authorization_check(*actions, reason:)
        raise ArgumentError, "name the action(s) to exempt" if actions.empty?
        raise ArgumentError, "an authorization exemption needs a reason" if reason.to_s.strip.empty?

        added = actions.flatten.to_h { |action| [ action.to_s, reason.to_s.strip ] }
        self.api_authorization_exemptions = api_authorization_exemptions.merge(added).freeze
      end
    end

    private

    def verify_api_authorization
      return unless response.successful?
      return if api_authorization_exemptions.key?(action_name)
      return if api_authorization_performed?

      api_authorization_not_verified!
    end

    def api_authorization_performed?
      return true if pundit_policy_authorized?

      READ_METHODS.include?(request.method) && pundit_policy_scoped?
    end

    def api_authorization_not_verified!
      exception = AuthorizationNotVerified.new("#{controller_path}##{action_name} answered #{response.status} without Pundit authorization")
      Rails.error.report(exception, handled: true, context: api_error_context)
      Rails.logger.error("[API] authorization not verified #{controller_path}##{action_name} request_id=#{request.request_id}")

      # The action has already rendered, so the response is overwritten in
      # place: body, status, content type and any file-download header.
      response.delete_header("Content-Disposition")
      self.response_body = api_error_body(:internal_error).to_json
      response.status = Rack::Utils.status_code(Api::Errors::STATUS_BY_CODE.fetch(:internal_error))
      response.content_type = "application/json; charset=utf-8"
    end
  end
end
