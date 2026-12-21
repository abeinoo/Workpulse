# Whether Active Record encryption is configured (owner decision M5): OTP
# challenges, registration links and API token grace payloads are encrypted, so
# none of them may be written without keys. Reports only the NAMES of missing
# settings, never values.
module EncryptionReadiness
  KEYS = %i[primary_key deterministic_key key_derivation_salt].freeze

  # A fixed throwaway value for verified?. It is not a secret and is never
  # stored, logged or returned.
  PROBE = "encryption-readiness-probe".freeze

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

  # Whether the configured keys really work (F2, 2026-12-21): PROBE is
  # encrypted and decrypted with Active Record's own encryptor and key
  # providers, once with the non-deterministic scheme (primary_key +
  # key_derivation_salt) and once with the deterministic one
  # (deterministic_key). Answers only true / false: any failure is swallowed,
  # so no ciphertext, plaintext, key or error message leaves this method.
  def verified?
    return false unless ready?

    encryptor = ActiveRecord::Encryption.encryptor
    deterministic = ActiveRecord::Encryption::DeterministicKeyProvider.new(ActiveRecord::Encryption.config.deterministic_key)
    round_trip?(encryptor, key_provider: ActiveRecord::Encryption.key_provider) &&
      round_trip?(encryptor, key_provider: deterministic, deterministic: true)
  rescue StandardError
    false
  end

  # The cipher takes `deterministic:` when encrypting only (decryption reads
  # what it needs from the message).
  def round_trip?(encryptor, key_provider:, deterministic: false)
    ciphertext = encryptor.encrypt(PROBE, key_provider: key_provider, cipher_options: { deterministic: deterministic })
    ciphertext != PROBE && encryptor.decrypt(ciphertext, key_provider: key_provider) == PROBE
  end
end
