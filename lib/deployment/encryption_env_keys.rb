module Deployment
  # Active Record encryption keys for PRODUCTION from the server's environment
  # (`/root/Workpulse/.env`, mode 600, passed by docker-compose.yml), so the
  # production keys never enter Git — not even the encrypted credentials file,
  # which every environment and every holder of config/master.key can read.
  # Required by config/environments/production.rb (before autoloading).
  #
  # All three or none. None: nothing changes (Rails keeps reading
  # credentials active_record_encryption.*; today there are none, so the
  # encrypted features stay unavailable). Some but not all, or a test-only key:
  # the boot stops with a message naming the variables — never a value.
  # Generate fresh values on the server (DEPLOY.md §6b); never reuse the
  # development keys.
  module EncryptionEnvKeys
    VARIABLES = {
      primary_key:         "ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY",
      deterministic_key:   "ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY",
      key_derivation_salt: "ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT"
    }.freeze
    TEST_KEY_PREFIX = "test-only-".freeze # config/environments/test.rb

    class ConfigurationError < StandardError; end

    module_function

    # { primary_key: …, deterministic_key: …, key_derivation_salt: … } or nil.
    def from_env(env = ENV)
      values = VARIABLES.transform_values { |variable| env[variable].to_s.strip }
      present = values.reject { |_setting, value| value.empty? }
      return nil if present.empty?

      if present.size < VARIABLES.size
        missing = VARIABLES.values_at(*(VARIABLES.keys - present.keys))
        raise ConfigurationError, "Active Record encryption keys incomplete: set #{missing.join(', ')} too"
      end
      test_keys = VARIABLES.values_at(*values.select { |_setting, value| value.start_with?(TEST_KEY_PREFIX) }.keys)
      raise ConfigurationError, "#{test_keys.join(', ')} must not be a test-only key" if test_keys.any?

      values
    end

    def apply(encryption_config, env = ENV)
      keys = from_env(env)
      keys&.each { |setting, value| encryption_config.public_send(:"#{setting}=", value) }
      keys.present?
    end
  end
end
