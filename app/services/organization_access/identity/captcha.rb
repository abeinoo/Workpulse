module OrganizationAccess
  module Identity
    # CAPTCHA gate for the anonymous OTP start endpoints (D10, TQ-10). Counts
    # start requests per IP per hour; above config/otp.yml captcha.threshold a
    # CAPTCHA would be required. No provider is configured yet, so above the
    # threshold the request is refused (fail closed, HTTP 429). The answer
    # depends only on the IP, never on the identifier (no enumeration).
    module Captcha
      WINDOW = 1.hour

      module_function

      def allow?(ip:, captcha_token: nil)
        count = Api::RateLimitStore.increment("otp-captcha:#{Digest::SHA256.hexdigest(ip.to_s)}", 1, expires_in: WINDOW)
        return true if count.nil? || count <= Flags.captcha_threshold

        verified_by_provider?(captcha_token)
      end

      # No CAPTCHA provider is integrated (D10: provider not chosen). When one
      # is, verify the token here; until then nothing passes (TQ-10).
      def verified_by_provider?(_token)
        return false if Flags.captcha_provider.nil?

        false
      end
    end
  end
end
