require "rails_helper"

# Production encryption readiness (audit M5; email sign-in added by F2, 2026-12-21).
RSpec.describe Deployment::EncryptionReadinessGuard do
  readiness_class = Struct.new(:ready, :missing_keys, :verified) do
    def ready? = ready
    def missing = missing_keys
    def verified? = verified
  end

  let(:ready_and_verified) { readiness_class.new(true, [], true) }
  let(:missing_keys)       { readiness_class.new(false, %i[primary_key deterministic_key key_derivation_salt], false) }
  let(:present_unverified) { readiness_class.new(true, [], false) }

  let(:api_tokens)    { described_class::API_TOKENS }
  let(:email_sign_in) { described_class::EMAIL_SIGN_IN }

  it "applies to production processes only" do
    expect(described_class.applies?(env: ActiveSupport::EnvironmentInquirer.new("production"), build_step: false)).to be(true)
    expect(described_class.applies?(env: ActiveSupport::EnvironmentInquirer.new("development"))).to be(false)
    expect(described_class.applies?(env: ActiveSupport::EnvironmentInquirer.new("test"))).to be(false)
  end

  it "does not apply during the image build's asset step (Deployment::BuildStep), and only then" do
    production = ActiveSupport::EnvironmentInquirer.new("production")
    expect(described_class.applies?(env: production, build_step: true)).to be(false)
    expect(described_class.applies?(env: production, build_step: false)).to be(true)
  end

  describe ".features" do
    def switch(api_tokens: false, otp_flows: false, email_otp: false)
      allow(OrganizationAccess::ApiTokens).to receive(:configured_on?).and_return(api_tokens)
      allow(OrganizationAccess::Identity::Flags).to receive(:global).and_return(otp_flows)
      methods = OrganizationAccess::Identity::SignInMethods
      allow(methods).to receive(:config).and_return(methods.config.merge(email_otp: email_otp))
    end

    it "is empty when nothing that writes encrypted data is on (the committed production state)" do
      switch
      expect(described_class.features).to eq([])
    end

    it "includes email sign-in exactly when config/authentication.yml email_otp is true" do
      switch(email_otp: true)
      expect(described_class.features).to eq([ email_sign_in ])
      switch(email_otp: "true") # only a real boolean switches it on
      expect(described_class.features).to eq([])
    end

    it "keeps the existing features" do
      switch(api_tokens: true, otp_flows: true)
      expect(described_class.features).to eq([ api_tokens, described_class::OTP_FLOWS ])
    end

    it "never asks for the phone sign-in switch (it will live in a table that may not exist at boot)" do
      switch
      described_class.features
      expect(OrganizationAccess::Identity::Flags).not_to have_received(:global).with("phone_sign_in")
      expect(OrganizationAccess::Identity::Flags).to have_received(:global).with("registration")
    end

    it "matches the committed production configuration: email sign-in only (API tokens and OTP flows off)" do
      production_auth = Rails.application.config_for(:authentication, env: "production")
      expect(production_auth[:email_otp]).to be(true)
      expect(Rails.application.config_for(:api_tokens, env: "production")[:enabled]).to be(false)
      expect(Rails.application.config_for(:otp, env: "production")[:flows].values.uniq).to eq([ false ])
    end
  end

  describe ".check!" do
    it "boots with no encrypted feature on, whatever the keys (imposes nothing on disabled features)" do
      expect { described_class.check!(features: [], readiness: missing_keys) }.not_to raise_error
      expect { described_class.check!(features: [], readiness: present_unverified) }.not_to raise_error
    end

    it "refuses email sign-in without the keys, naming the missing settings only" do
      expect { described_class.check!(features: [ email_sign_in ], readiness: missing_keys) }
        .to raise_error(described_class::NotReady,
                        /missing: primary_key, deterministic_key, key_derivation_salt\) but email sign-in/)
    end

    it "refuses email sign-in when the keys are present but fail the encrypt/decrypt round trip" do
      expect { described_class.check!(features: [ email_sign_in ], readiness: present_unverified) }
        .to raise_error(described_class::NotReady, /failed verification \(encrypt\/decrypt round trip\)/)
    end

    it "boots email sign-in with verified keys" do
      expect { described_class.check!(features: [ email_sign_in ], readiness: ready_and_verified) }.not_to raise_error
    end

    it "keeps the existing presence-only rule for the other features (unchanged behaviour)" do
      expect { described_class.check!(features: [ api_tokens ], readiness: missing_keys) }
        .to raise_error(described_class::NotReady, /missing: .* but API tokens/)
      expect { described_class.check!(features: [ api_tokens ], readiness: present_unverified) }.not_to raise_error
    end

    it "uses the real EncryptionReadiness by default (the test keys pass)" do
      expect { described_class.check!(features: [ email_sign_in ]) }.not_to raise_error
    end
  end

  it "is wired into every production boot by its initializer" do
    initializer = Rails.root.join("config/initializers/encryption_readiness_guard.rb").read
    expect(initializer).to include("Deployment::EncryptionReadinessGuard.check! if Deployment::EncryptionReadinessGuard.applies?")
    expect(initializer).to include("after_initialize")
  end
end
