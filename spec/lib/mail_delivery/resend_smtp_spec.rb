require "rails_helper"
require Rails.root.join("lib/mail_delivery/resend_smtp").to_s

# Production-only Resend SMTP settings (docs/operations/resend_email_configuration.md).
RSpec.describe MailDelivery::ResendSmtp do
  let(:key) { "re_test_#{SecureRandom.hex(12)}" } # a fake key: never a real one in a spec
  let(:env) { { "RESEND_API_KEY" => key } }

  it "configures nothing without an API key" do
    expect(described_class.from_env({})).to be_nil
    expect(described_class.from_env("RESEND_API_KEY" => "  ", "RESEND_FROM_EMAIL" => "x@3asb.com")).to be_nil
  end

  it "defaults to smtp.resend.com:587 with STARTTLS, user resend, plain auth and short timeouts" do
    config = described_class.from_env(env)
    expect(config.smtp_settings).to eq(address: "smtp.resend.com", port: 587, user_name: "resend", password: key,
                                       authentication: :plain, open_timeout: 5, read_timeout: 10, enable_starttls: true)
    expect(config.from).to eq("3asb <no-reply@3asb.com>") # MailDelivery::DEFAULT_SENDER
  end

  it "uses implicit TLS on 465 / 2465 and STARTTLS on 587 / 2587, and honours the other variables" do
    tls = described_class.from_env(env.merge("RESEND_SMTP_PORT" => "465", "RESEND_SMTP_ADDRESS" => "smtp.example.test",
                                             "RESEND_SMTP_USERNAME" => "someone"))
    expect(tls.smtp_settings).to include(port: 465, tls: true, address: "smtp.example.test", user_name: "someone")
    expect(tls.smtp_settings).not_to have_key(:enable_starttls)
    expect(described_class.from_env(env.merge("RESEND_SMTP_PORT" => "2587")).smtp_settings).to include(enable_starttls: true)
    expect(described_class.from_env(env.merge("RESEND_SMTP_PORT" => "2465")).smtp_settings).to include(tls: true)
  end

  it "uses the one sender (lib/mail_delivery/sender.rb), overridable by RESEND_FROM_EMAIL" do
    expect(described_class.from_env(env).from).to eq("3asb <no-reply@3asb.com>")
    expect(described_class.from_env(env.merge("RESEND_FROM_EMAIL" => "Other <x@example.com>")).from).to eq("Other <x@example.com>")
  end

  it "fails fast on an invalid port, naming the variable but never the key" do
    [ "25", "abc", "587x", "0" ].each do |port|
      expect { described_class.from_env(env.merge("RESEND_SMTP_PORT" => port)) }
        .to raise_error(described_class::ConfigurationError, /RESEND_SMTP_PORT/) { |e| expect(e.message).not_to include(key) }
    end
  end

  it "never prints the key" do
    config = described_class.from_env(env)
    expect([ config.inspect, config.to_s, "#{config}" ]).to all(include("[password redacted]"))
    expect([ config.inspect, config.to_s ].join).not_to include(key)
  end
end
