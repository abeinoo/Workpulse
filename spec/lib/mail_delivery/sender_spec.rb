require "rails_helper"
require Rails.root.join("lib/mail_delivery/sender").to_s

# The one sender identity of 3asb's email (lib/mail_delivery/sender.rb).
RSpec.describe MailDelivery do
  it "is exactly 3asb <no-reply@3asb.com> by default" do
    expect(described_class::DEFAULT_SENDER).to eq("3asb <no-reply@3asb.com>")
    expect(described_class.sender({})).to eq("3asb <no-reply@3asb.com>")
    expect(described_class.sender("RESEND_FROM_EMAIL" => "   ")).to eq("3asb <no-reply@3asb.com>")
  end

  it "lets a deployment override it with RESEND_FROM_EMAIL" do
    expect(described_class.sender("RESEND_FROM_EMAIL" => " Other <x@example.com> ")).to eq("Other <x@example.com>")
  end

  describe "domain (production accepts only #{MailDelivery::SENDER_DOMAIN})" do
    it "reads the domain of a named or bare address, case-insensitively" do
      expect(described_class.sender_domain("3asb <no-reply@3asb.com>")).to eq("3asb.com")
      expect(described_class.sender_domain("no-reply@3ASB.com")).to eq("3asb.com")
      expect(described_class.sender_domain(" Ops Team <ops@3asb.com> ")).to eq("3asb.com")
    end

    it "accepts the default sender and an override at exactly 3asb.com" do
      expect(described_class.sender_domain_allowed?(described_class::DEFAULT_SENDER)).to be(true)
      expect(described_class.sender_domain_allowed?("Alerts <alerts@3asb.com>")).to be(true)
    end

    it "rejects other domains, subdomains, look-alikes and malformed values" do
      [ "x@workpulse.com", "from@example.com", "x@mail.3asb.com", "x@3asb.com.evil.test", "x@evil3asb.com",
        "3asb.com", "<@3asb.com>", "a@b@3asb.com", "two <a@3asb.com>, <b@3asb.com>", "", nil ].each do |value|
        expect(described_class.sender_domain_allowed?(value)).to be(false), "accepted #{value.inspect}"
      end
    end
  end

  describe "alignment: every mail path uses the one sender" do
    it "is ApplicationMailer's default from (no placeholder)" do
      from = ApplicationMailer.default[:from]
      value = from.respond_to?(:call) ? ApplicationMailer.new.instance_exec(&from) : from
      expect(value).to eq(described_class.sender)
    end

    it "is Devise's mailer_sender" do
      expect(Devise.mailer_sender).to eq(described_class.sender)
    end

    it "is the email channel's sender wherever the channel defines one" do
      sender = Messaging::Config.channel("email").sender
      expect(sender).to eq(described_class.sender) unless sender.nil?
      production = Rails.application.config_for(:messaging, env: "production").dig(:channels, :email, :sender)
      expect(production).to eq(described_class.sender)
    end
  end

  it "is the only place the code or configuration spells out the sender" do
    files = Dir[Rails.root.join("{app,config,lib}/**/*.{rb,yml,erb,rake}")].reject { |f| f.end_with?("lib/mail_delivery/sender.rb") }
    offenders = files.select { |f| File.read(f).match?(/no-reply@3asb\.com|3asb Authentication/) }
    expect(offenders.map { |f| f.delete_prefix("#{Rails.root}/") }).to be_empty
  end
end
