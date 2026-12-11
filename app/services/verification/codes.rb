module Verification
  # Code generation and HMAC digests (D17: 6 digits, HMAC-SHA256, constant-time
  # comparison). The key is derived from the application secret; the HMAC input
  # binds the code to its challenge and purpose, so a digest is useless for any
  # other challenge or purpose.
  module Codes
    module_function

    def generate
      SecureRandom.random_number(10**Policy::CODE_LENGTH).to_s.rjust(Policy::CODE_LENGTH, "0")
    end

    def digest(challenge, code)
      OpenSSL::HMAC.hexdigest("SHA256", key, "#{challenge.public_id}:#{challenge.purpose}:#{code}")
    end

    def matches?(challenge, code)
      return false if challenge.code_digest.blank? || code.blank?

      ActiveSupport::SecurityUtils.secure_compare(challenge.code_digest, digest(challenge, code))
    end

    def key
      @key ||= Rails.application.key_generator.generate_key("verification/code/v1", 32)
    end

    private_class_method :key
  end
end
