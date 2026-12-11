module OrganizationAccess
  module Identity
    # Absolute links sent to people (activation invites, registration approval,
    # registration links / QR) use the configured canonical host
    # (action_mailer.default_url_options — APP_HOST in production), never the
    # Host header of the administrator's request (audit L5).
    module PublicUrls
      module_function

      def activation_url = helpers.new_users_activation_url(**options)

      def join_url(token) = helpers.join_url(registration_token: token, **options)

      def options
        configured = (Rails.application.config.action_mailer.default_url_options || {}).symbolize_keys
        raise ArgumentError, "configure action_mailer.default_url_options (APP_HOST)" if configured[:host].blank?

        { protocol: Rails.env.production? ? "https" : "http" }.merge(configured)
      end

      def helpers = Rails.application.routes.url_helpers
    end
  end
end
