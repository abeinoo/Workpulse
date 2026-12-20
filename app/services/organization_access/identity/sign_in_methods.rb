module OrganizationAccess
  module Identity
    # Which sign-in methods the public API offers (config/authentication.yml;
    # docs/architecture/authentication_modernization.md §3).
    module SignInMethods
      # When ordinary API password login was deprecated (RFC 9745 Deprecation).
      PASSWORD_LOGIN_DEPRECATED_AT = Time.utc(2026, 12, 19).freeze

      module_function

      # Email one-time-code sign-in: switched on, encryption configured (the
      # challenge stores its destination encrypted) and the email channel live.
      def email_otp_enabled?
        config[:email_otp] == true && EncryptionReadiness.ready? && Messaging.live?("email")
      end

      # Ordinary password login through the API (deprecated; on by default so
      # existing clients keep working until the owner switches it off).
      def password_login_enabled? = config[:password_login] != false

      def password_login_sunset
        value = config[:password_login_sunset].to_s.presence
        value && Time.iso8601(value.include?("T") ? value : "#{value}T00:00:00Z")
      end

      def config = @config ||= Rails.application.config_for(:authentication)

      # Specs only.
      def reset! = @config = nil
    end
  end
end
