require "rails_helper"
require Rails.root.join("lib/mail_delivery/development_delivery").to_s

# Explicit, development-only real email (docs/operations/resend_email_configuration.md §9).
RSpec.describe MailDelivery::DevelopmentDelivery do
  let(:key) { "re_test_#{SecureRandom.hex(12)}" } # a fake key: never a real one in a spec

  it "changes nothing unless DEVELOPMENT_EMAIL_DELIVERY=resend" do
    expect(described_class.configuration({})).to be_nil
    expect(described_class.configuration("DEVELOPMENT_EMAIL_DELIVERY" => " ", "RESEND_API_KEY" => key)).to be_nil
    expect(described_class.configuration("RESEND_API_KEY" => key)).to be_nil # a key alone never turns it on
  end

  it "uses the Resend defaults (smtp.resend.com:587, STARTTLS, user resend) and the 3asb sender" do
    config = described_class.configuration("DEVELOPMENT_EMAIL_DELIVERY" => "resend", "RESEND_API_KEY" => key)
    expect(config.smtp_settings).to include(address: "smtp.resend.com", port: 587, user_name: "resend",
                                            authentication: :plain, enable_starttls: true, password: key)
    expect(config.from).to eq("3asb <no-reply@3asb.com>")
    expect(config.inspect).not_to include(key)
  end

  it "fails clearly, naming variables only, when opted in without a key or with an unknown value" do
    expect { described_class.configuration("DEVELOPMENT_EMAIL_DELIVERY" => "resend") }
      .to raise_error(MailDelivery::ResendSmtp::ConfigurationError, /RESEND_API_KEY.*\.env\.development\.local/)
    expect { described_class.configuration("DEVELOPMENT_EMAIL_DELIVERY" => "smtp", "RESEND_API_KEY" => key) }
      .to raise_error(MailDelivery::ResendSmtp::ConfigurationError, /DEVELOPMENT_EMAIL_DELIVERY/) { |e| expect(e.message).not_to include(key) }
  end
end
