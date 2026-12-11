# Whether Active Record encryption is configured (owner decision M5): OTP
# challenges, registration links and API token grace payloads are encrypted, so
# none of them may be written without keys. Reports only the NAMES of missing
# settings, never values.
module EncryptionReadiness
  KEYS = %i[primary_key deterministic_key key_derivation_salt].freeze

  module_function

  def ready? = missing.empty?

  def missing
    KEYS.reject { |key| present?(key) }
  end

  def present?(key)
    ActiveRecord::Encryption.config.public_send(key).present?
  rescue ActiveRecord::Encryption::Errors::Configuration
    false
  end
end
