module OrganizationAccess
  module Identity
    # The one web origin that may use the phone sign-in cookie
    # (docs/architecture/phone_otp_sign_in.md §8.5.1; D-3, O6, O9).
    #
    # A configured constant, compared byte for byte with the Origin header.
    # Never derived from the request: production accepts any Host header, so an
    # attacker could choose it.
    module PhoneSignInOrigin
      class Misconfigured < StandardError; end

      module_function

      # nil when phone sign-in must not be offered: in production APP_HOST has
      # to produce exactly the approved origin (config/phone_sign_in.yml).
      def trusted(env: Rails.env, host: mailer_host)
        configured = Rails.application.config_for(:phone_sign_in, env: env.to_s)[:trusted_origin].presence
        return configured unless env.to_s == "production"

        configured if configured == "https://#{host}"
      end

      # Called once at boot in production (config/initializers/phone_sign_in_origin_check.rb).
      def report_misconfiguration
        return if trusted

        Rails.error.report(Misconfigured.new("APP_HOST does not give the approved origin: phone sign-in is not offered"),
                           handled: true, severity: :warning)
      end

      def mailer_host = (Rails.application.config.action_mailer.default_url_options || {}).symbolize_keys[:host]
    end
  end
end
