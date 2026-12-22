module OrganizationAccess
  module Identity
    # The one web origin that may use the phone sign-in cookie
    # (docs/architecture/phone_otp_sign_in.md §8.5.1, §2.13; D-3, O6).
    #
    # A configured constant (config/phone_sign_in.yml), compared byte for byte
    # with the Origin header. Never derived from the request: production
    # accepts any Host header, so an attacker could choose it.
    #
    # Owner decision 2026-12-22 (§2.13): production is the 3asb web app's own
    # origin, https://3asb.com, which is NOT the backend host APP_HOST
    # (workpulse.info: admin pages and the links in emails). The two are no
    # longer tied together.
    module PhoneSignInOrigin
      class Misconfigured < StandardError; end

      # What a production value must look like: https, a lower-case DNS name
      # with at least one dot, default port, nothing after the host. No
      # wildcard, IP literal, port, path, userinfo or trailing dot.
      LABEL = /[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?/
      PRODUCTION_FORM = %r{\Ahttps://#{LABEL}(?:\.#{LABEL})+\z}
      NEVER_IN_PRODUCTION = %w[localhost example.com].freeze

      module_function

      # The trusted origin, or nil when phone sign-in must not be offered. In
      # production the configured value must have the production form (fail
      # closed; reported once at boot).
      def trusted(env: Rails.env)
        configured = Rails.application.config_for(:phone_sign_in, env: env.to_s)[:trusted_origin].presence
        return configured unless env.to_s == "production"

        configured if production_form?(configured)
      end

      def production_form?(origin)
        return false unless origin.is_a?(String) && PRODUCTION_FORM.match?(origin)

        host = origin.delete_prefix("https://")
        return false if host.match?(/\A[0-9.]+\z/)

        NEVER_IN_PRODUCTION.none? { |name| host == name || host.end_with?(".#{name}") }
      end

      # Called once at boot in production (config/initializers/phone_sign_in_origin_check.rb).
      def report_misconfiguration
        return if trusted

        Rails.error.report(Misconfigured.new("config/phone_sign_in.yml production trusted_origin is not a valid https " \
                                             "origin: phone sign-in is not offered"),
                           handled: true, severity: :warning)
      end
    end
  end
end
