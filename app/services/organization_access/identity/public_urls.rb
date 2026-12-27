module OrganizationAccess
  module Identity
    # Absolute links sent to people (registration links / QR) use the
    # configured canonical host (action_mailer.default_url_options — APP_HOST
    # in production), never the Host header of the administrator's request
    # (audit L5). Account invitation links point at the 3asb web app's
    # activation page (config/account_invitations.yml activation_origin).
    module PublicUrls
      module_function

      # The 3asb activation page for an invitation token. The token rides in
      # the query string because the link is opened from a message; the page
      # removes it from the address bar after reading it and sends it only in
      # JSON bodies.
      def invitation_url(token)
        origin = Rails.application.config_for(:account_invitations)[:activation_origin].to_s.chomp("/")
        raise ArgumentError, "configure account_invitations.activation_origin" if origin.blank?

        "#{origin}/activate?#{{ invitation: token }.to_query}"
      end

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
