require "rails_helper"
require Rails.root.join("lib/development/whatsapp_delivery").to_s

# Development-only real WhatsApp delivery (local end-to-end test against a Meta
# test number): explicit opt-in, valid E.164 recipients (Meta's own test
# account decides which ones it accepts), and development-only credentials.
# Test and production are never affected.
RSpec.describe Development::WhatsappDelivery do
  let(:opted_in) { { "DEVELOPMENT_WHATSAPP_DELIVERY" => "meta" } }

  describe ".enabled?" do
    it "is off by default, and always off outside development whatever the environment holds" do
      expect(described_class.enabled?(env: {}, rails_env: "development")).to be(false)
      expect(described_class.enabled?(env: { "DEVELOPMENT_WHATSAPP_DELIVERY" => " " }, rails_env: "development")).to be(false)
      %w[test production].each do |rails_env|
        expect(described_class.enabled?(env: opted_in, rails_env: rails_env)).to be(false)
        expect(described_class.allowed_countries(env: opted_in, rails_env: rails_env)).to eq([])
        expect(described_class.network_allowed?(env: opted_in, rails_env: rails_env)).to be(false)
      end
    end

    it "is on only for exactly \"meta\" in development, and refuses any other value naming the variable only" do
      expect(described_class.enabled?(env: opted_in, rails_env: "development")).to be(true)
      expect { described_class.enabled?(env: { "DEVELOPMENT_WHATSAPP_DELIVERY" => "yes" }, rails_env: "development") }
        .to raise_error(described_class::ConfigurationError, 'DEVELOPMENT_WHATSAPP_DELIVERY must be blank or "meta"')
    end

    it "needs no recipient list: the opt-in alone is the switch" do
      expect(described_class.enabled?(env: opted_in, rails_env: "development")).to be(true)
      expect(described_class).not_to respond_to(:recipients)
      expect(described_class.constants).not_to include(:RECIPIENTS_VARIABLE)
    end
  end

  describe ".valid_recipient?" do
    it "accepts any valid canonical E.164 number, of any country" do
      %w[+201012345678 +966501234567 +971501234567 +14155552671 +447911123456].each do |number|
        expect(described_class.valid_recipient?(number)).to be(true), number
      end
    end

    it "rejects anything else" do
      [ nil, "", "201012345678", "01012345678", "+20 101 234 5678", "+2001012345678", "+20101234",
        "+201012345678;+1", "+0201012345678", "+20101234567890123" ].each do |value|
        expect(described_class.valid_recipient?(value)).to be(false), value.inspect
      end
    end
  end

  describe ".allowed_countries" do
    it "lists every ISO country when opted in (no local restriction) and none when off" do
      countries = described_class.allowed_countries(env: opted_in, rails_env: "development")
      expect(countries).to include("EG", "SA", "AE", "US", "GB")
      expect(countries).to all(match(/\A[A-Z]{2}\z/))
      expect(countries.size).to be > 200
      expect(described_class.allowed_countries(env: {}, rails_env: "development")).to eq([])
    end
  end

  describe ".network_allowed? (development-only credentials)" do
    def application(root, content_path)
      instance_double(Rails::Application, root: Pathname(root),
                                          config: double(credentials: double(content_path: Pathname(content_path))))
    end

    it "is allowed only with config/credentials/development.yml.enc, never the shared credentials file" do
      Dir.mktmpdir do |root|
        dev = File.join(root, "config/credentials/development.yml.enc")
        shared = File.join(root, "config/credentials.yml.enc")

        expect { described_class.network_allowed?(env: opted_in, rails_env: "development", application: application(root, shared)) }
          .to raise_error(described_class::ConfigurationError, %r{needs config/credentials/development\.yml\.enc})

        # The development path, but the file does not exist (Rails would have fallen back).
        expect { described_class.network_allowed?(env: opted_in, rails_env: "development", application: application(root, dev)) }
          .to raise_error(described_class::ConfigurationError)

        FileUtils.mkdir_p(File.dirname(dev))
        File.write(dev, "x")
        expect(described_class.network_allowed?(env: opted_in, rails_env: "development", application: application(root, dev)))
          .to be(true)
        expect(described_class.network_allowed?(env: {}, rails_env: "development", application: application(root, dev)))
          .to be(false)
      end
    end
  end
end
