require "rails_helper"
require Rails.root.join("lib/deployment/encryption_env_keys").to_s

# Production Active Record encryption keys from the server environment (2026-12-21).
RSpec.describe Deployment::EncryptionEnvKeys do
  # Fake values made for this spec only — never real keys.
  let(:env) do
    { "ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY"         => "spec-primary-#{SecureRandom.hex(8)}",
      "ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY"   => "spec-deterministic-#{SecureRandom.hex(8)}",
      "ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT" => "spec-salt-#{SecureRandom.hex(8)}" }
  end

  it "changes nothing when none of the three is set (credentials stay the source)" do
    expect(described_class.from_env({})).to be_nil
    expect(described_class.from_env(env.transform_values { "  " })).to be_nil
    config = ActiveSupport::OrderedOptions.new
    expect(described_class.apply(config, {})).to be(false)
    expect(config).to be_empty
  end

  it "reads all three, stripped" do
    padded = env.transform_values { |value| " #{value} " }
    expect(described_class.from_env(padded)).to eq(
      primary_key: env["ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY"],
      deterministic_key: env["ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY"],
      key_derivation_salt: env["ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT"]
    )
  end

  it "applies them to the encryption configuration" do
    config = ActiveSupport::OrderedOptions.new
    expect(described_class.apply(config, env)).to be(true)
    expect(config.to_h).to eq(primary_key: env["ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY"],
                              deterministic_key: env["ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY"],
                              key_derivation_salt: env["ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT"])
  end

  it "refuses an incomplete set, naming the missing variables and no value" do
    partial = env.except("ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT")
    expect { described_class.from_env(partial) }.to raise_error(described_class::ConfigurationError) { |error|
      expect(error.message).to include("ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT")
      expect(error.message).not_to include(*partial.values)
    }
  end

  it "refuses the test-only keys" do
    test_env = env.merge("ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY" => "test-only-primary-key-otp-0000000000000000")
    expect { described_class.from_env(test_env) }
      .to raise_error(described_class::ConfigurationError, /ACTIVE_RECORD_ENCRYPTION_PRIMARY_KEY must not be a test-only key/)
  end

  it "is applied by config/environments/production.rb and passed by docker-compose.yml" do
    expect(Rails.root.join("config/environments/production.rb").read)
      .to include("Deployment::EncryptionEnvKeys.apply(config.active_record.encryption)")
    compose = YAML.safe_load(Rails.root.join("docker-compose.yml").read, aliases: true)
    web_env = compose.dig("services", "web", "environment")
    described_class::VARIABLES.each_value do |variable|
      expect(web_env[variable]).to eq("${#{variable}:-}")
    end
  end
end
