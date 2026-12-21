require "rails_helper"

RSpec.describe EncryptionReadiness do
  it "is ready with the configured (test) keys" do
    expect(described_class.ready?).to be(true)
    expect(described_class.missing).to eq([])
  end

  it "names (never shows) missing settings and refuses OTP issuance" do
    allow(ActiveRecord::Encryption.config).to receive(:primary_key)
      .and_raise(ActiveRecord::Encryption::Errors::Configuration, "Missing Active Record encryption credential")
    expect(described_class.ready?).to be(false)
    expect(described_class.missing).to eq([ :primary_key ])
    result = Verification.issue(purpose: "contact_verification", channel: "sms", destination: "+201012345678", locale: "en")
    expect(result.error).to eq(:channel_unavailable)
    expect(Verification::Challenge.count).to eq(0)
  end

  # F2 (2026-12-21): the keys must really encrypt and decrypt, not just exist.
  describe ".verified?" do
    it "passes a real round trip with the configured keys, non-deterministic and deterministic" do
      encryptor = ActiveRecord::Encryption.encryptor
      expect(encryptor).to receive(:encrypt).twice.and_call_original
      expect(encryptor).to receive(:decrypt).twice.and_call_original
      expect(described_class.verified?).to be(true)
    end

    it "fails (never raises) when a key is missing" do
      allow(ActiveRecord::Encryption.config).to receive(:deterministic_key)
        .and_raise(ActiveRecord::Encryption::Errors::Configuration, "Missing Active Record encryption credential")
      expect(described_class.verified?).to be(false)
    end

    it "fails without leaking anything when decryption does not return the probe" do
      allow(ActiveRecord::Encryption.encryptor).to receive(:decrypt).and_return("something else")
      expect(described_class.verified?).to be(false)
    end

    it "fails without leaking anything when the cipher raises" do
      allow(ActiveRecord::Encryption.encryptor).to receive(:encrypt)
        .and_raise(ActiveRecord::Encryption::Errors::Encryption, "secret-bearing message")
      expect { expect(described_class.verified?).to be(false) }.not_to output.to_stdout
    end

    it "fails when encryption is a no-op (ciphertext equals the probe)" do
      allow(ActiveRecord::Encryption.encryptor).to receive(:encrypt) { |text, **| text }
      allow(ActiveRecord::Encryption.encryptor).to receive(:decrypt) { |text, **| text }
      expect(described_class.verified?).to be(false)
    end

    it "fails when keys that encrypted the probe cannot decrypt it (wrong key)" do
      real = ActiveRecord::Encryption.encryptor
      other = ActiveRecord::Encryption::DerivedSecretKeyProvider.new("a-different-primary-key-0000000000000")
      allow(real).to receive(:decrypt).and_wrap_original do |original, text, **options|
        original.call(text, **options.merge(key_provider: other))
      end
      expect(described_class.verified?).to be(false)
    end
  end
end
