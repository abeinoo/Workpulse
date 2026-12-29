require "rails_helper"

# M-1 (security audit 2026-12-21): SMS and WhatsApp share one country
# allow-list, enforced when config/messaging.yml is loaded and at boot.
RSpec.describe Messaging::Config do
  def settings(sms:, whatsapp:)
    channels = {}
    channels[:sms] = { allowed_countries: sms } unless sms == :missing
    channels[:whatsapp] = { allowed_countries: whatsapp } unless whatsapp == :missing
    { channels: channels }
  end

  describe ".validate! (SMS and WhatsApp allowed_countries must be identical)" do
    it "accepts identical non-empty lists" do
      expect(described_class.validate!(settings(sms: %w[EG SA AE], whatsapp: %w[EG SA AE]))).to be(true)
    end

    it "accepts identical empty lists, however they are written (empty keeps meaning: any country, not live)" do
      expect(described_class.validate!(settings(sms: [], whatsapp: []))).to be(true)
      expect(described_class.validate!(settings(sms: nil, whatsapp: []))).to be(true)
      expect(described_class.validate!(settings(sms: :missing, whatsapp: :missing))).to be(true)
    end

    it "rejects mismatched lists, naming both lists and nothing else" do
      [
        [ %w[EG SA], %w[EG] ],
        [ %w[EG], [] ],
        [ [], %w[SA] ],
        [ %w[EG], %w[SA] ]
      ].each do |sms, whatsapp|
        expect { described_class.validate!(settings(sms: sms, whatsapp: whatsapp)) }
          .to raise_error(described_class::Invalid,
                          /channels\.sms and channels\.whatsapp must have identical allowed_countries \(sms: .*, whatsapp: .*\)/)
      end
    end

    it "treats the lists as sets: order, letter case and repeats do not matter (the channels' own normalization)" do
      expect(described_class.validate!(settings(sms: %w[SA EG], whatsapp: %w[eg SA EG]))).to be(true)
    end

    it "keeps the existing country-code behavior: codes are not validated, only compared" do
      expect(described_class.validate!(settings(sms: %w[EG XX], whatsapp: %w[XX EG]))).to be(true)
      expect { described_class.validate!(settings(sms: %w[EG XX], whatsapp: %w[EG])) }.to raise_error(described_class::Invalid)
    end
  end

  describe "loading" do
    after { described_class.reload! }

    it "accepts the shipped configuration of every environment" do
      %w[development test production].each do |env|
        loaded = Rails.application.config_for(:messaging, env: env).deep_symbolize_keys
        expect(described_class.validate!(loaded)).to be(true), env
      end
    end

    it "refuses a mismatched file on first use — nothing copied, nothing used — and on every later use" do
      described_class.reload!
      allow(Rails.application).to receive(:config_for).and_call_original
      allow(Rails.application).to receive(:config_for).with(:messaging).and_return(
        { channels: { sms: { allowed_countries: %w[EG SA] }, whatsapp: { allowed_countries: %w[EG] } } }
      )

      2.times { expect { described_class.channel("sms") }.to raise_error(described_class::Invalid) }
      expect { described_class.channel("whatsapp") }.to raise_error(described_class::Invalid)
    end

    it "shares one normalization between validation and the channels" do
      expect(described_class.channel("sms").allowed_countries).to eq(described_class.channel("whatsapp").allowed_countries)
    end
  end

  it "is checked at boot by an initializer that reads only config/messaging.yml" do
    initializer = Rails.root.join("config/initializers/messaging_configuration_check.rb").read
    expect(initializer).to include("Messaging::Config.validate!(Rails.application.config_for(:messaging)")
  end

  # lib/development/whatsapp_delivery.rb: the development section changes only
  # with DEVELOPMENT_WHATSAPP_DELIVERY=meta; test and production never change.
  describe "development WhatsApp opt-in (config/messaging.yml)" do
    def load_for(rails_env, env = {})
      stub_const("ENV", ENV.to_h.except("DEVELOPMENT_WHATSAPP_DELIVERY", "DEVELOPMENT_WHATSAPP_RECIPIENTS").merge(env))
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new(rails_env))
      Rails.application.config_for(:messaging, env: rails_env).deep_symbolize_keys
    end

    let(:opted_in) { { "DEVELOPMENT_WHATSAPP_DELIVERY" => "meta" } }
    let(:every_country) { Phonelib.phone_data.keys.grep(/\A[A-Z]{2}\z/).sort }

    it "keeps development as before without the opt-in" do
      settings = load_for("development")
      expect(settings.dig(:channels, :whatsapp)).to include(adapter: "fake", live: false, allowed_countries: [])
      expect(settings.dig(:channels, :sms)).to include(adapter: "fake", live: false, allowed_countries: [])
      expect(settings.dig(:providers, :meta_whatsapp, :api_version)).to be_nil
      expect(described_class.validate!(settings)).to be(true)
    end

    it "selects the live Meta adapter, every country on both phone channels, when opted in (no recipient list)" do
      settings = load_for("development", opted_in)
      expect(settings.dig(:channels, :whatsapp)).to include(adapter: "meta_whatsapp", live: true, enabled: true,
                                                            allowed_countries: every_country)
      expect(settings.dig(:channels, :sms)).to include(adapter: "fake", live: false, allowed_countries: every_country)
      expect(every_country).to include("EG", "SA", "US")
      expect(settings.dig(:providers, :meta_whatsapp)).to include(api_version: "v27.0")
      expect(settings.dig(:providers, :meta_whatsapp, :templates, :verification_code, :languages)).to eq(
        en: { name: "workpulse_login_otp", language: "en" }, ar: { name: "workpulse_ar_login_otp", language: "ar" }
      )
      expect(described_class.validate!(settings)).to be(true)
    end

    it "never changes test or production, whatever the environment holds" do
      { "test" => %w[EG SA AE], "production" => [] }.each do |rails_env, countries|
        settings = load_for(rails_env, opted_in)
        expect(settings.dig(:channels, :whatsapp)).to include(adapter: "fake", allowed_countries: countries)
        expect(settings.dig(:providers, :meta_whatsapp, :api_version)).to be_nil
      end
      expect(load_for("production", opted_in).dig(:channels, :whatsapp)).to include(enabled: false, live: false)
    end
  end
end
