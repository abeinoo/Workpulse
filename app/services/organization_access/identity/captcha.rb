module OrganizationAccess
  module Identity
    # CAPTCHA gate for the anonymous OTP starts (D10, TQ-10; shared-IP policy,
    # audit M7). A branch's staff share one IP, so the IP alone never decides:
    #
    #   * distinct identifiers per IP per hour — each employee types their own
    #     phone / email (repeats count once); sweeping many identifiers from one
    #     IP crosses the threshold;
    #   * starts per identifier per hour, from any IP — one destination attacked
    #     from many addresses.
    #
    # Above either threshold a CAPTCHA is required. No provider is integrated
    # yet, so such a request is refused (fail closed, HTTP 429). Both counters
    # depend only on what was typed and the IP, never on whether an account
    # exists (no enumeration). Keys hold digests only.
    module Captcha
      WINDOW = 1.hour

      module_function

      def allow?(ip:, identifier:, captcha_token: nil)
        return true unless required?(ip: ip, identifier: identifier)

        verified_by_provider?(captcha_token)
      end

      def required?(ip:, identifier:)
        ip_key = digest(ip)
        id_key = digest(Identity::AnonymousChallenge.lookup_key(identifier))
        first_time = Rails.cache.write("otp-captcha:seen:#{ip_key}:#{id_key}", true, expires_in: WINDOW, unless_exist: true)
        distinct = first_time ? increment("otp-captcha:distinct:#{ip_key}") : Rails.cache.read("otp-captcha:distinct:#{ip_key}").to_i
        per_identifier = increment("otp-captcha:identifier:#{id_key}")

        distinct > Flags.captcha_distinct_identifiers_per_ip || per_identifier > Flags.captcha_starts_per_identifier
      end

      # No CAPTCHA provider is integrated (D10: provider not chosen). When one
      # is, verify the token here; until then nothing passes (TQ-10).
      def verified_by_provider?(_token)
        false
      end

      def increment(key) = Api::RateLimitStore.increment(key, 1, expires_in: WINDOW).to_i

      def digest(value) = Digest::SHA256.hexdigest(value.to_s)
    end
  end
end
