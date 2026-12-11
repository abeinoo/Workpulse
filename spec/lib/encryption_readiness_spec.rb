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
end
