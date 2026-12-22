require "rails_helper"

# The one trusted web origin (docs/architecture/phone_otp_sign_in.md §8.5.1, §2.13; T35).
RSpec.describe OrganizationAccess::Identity::PhoneSignInOrigin do
  def configure(env, value)
    real = Rails.application.method(:config_for)
    allow(Rails.application).to receive(:config_for) do |name, **options|
      name.to_s == "phone_sign_in" && options[:env].to_s == env ? { trusted_origin: value } : real.call(name, **options)
    end
  end

  it "is https://3asb.com in production: the owner-approved 3asb web origin (§2.13), a literal not read from the environment" do
    expect(described_class.trusted(env: "production")).to eq("https://3asb.com")
    expect(File.read(Rails.root.join("config/phone_sign_in.yml"))[/^production:\n(?:  .*\n?)+/]).not_to include("<%")
  end

  it "does not depend on APP_HOST, which stays the backend host for admin pages and email links" do
    %w[workpulse.info 3asb.com example.com].each do |host|
      allow(Rails.application.config.action_mailer).to receive(:default_url_options).and_return(host: host)
      expect(described_class.trusted(env: "production")).to eq("https://3asb.com"), host
    end
  end

  it "keeps phone sign-in off in production when the configured value is not a plain https origin (fail closed)" do
    [ nil, "", "3asb.com", "http://3asb.com", "HTTPS://3ASB.COM", "https://3ASB.com", "https://3asb.com/", "https://3asb.com:443",
      "https://3asb.com.", "https://*.3asb.com", "https://.3asb.com", "https://user@3asb.com", "https://3asb.com/sign-in",
      "https://135.181.46.35", "https://localhost", "https://example.com", "https://app.example.com", "https://3asb",
      "https://3asb.com, https://www.3asb.com", " https://3asb.com", "https://-3asb.com" ].each do |value|
      configure("production", value)
      expect(described_class.trusted(env: "production")).to be_nil, value.inspect
    end
    configure("production", "https://www.3asb.com")
    expect(described_class.trusted(env: "production")).to eq("https://www.3asb.com") # form only; the value itself is the owner's
  end

  it "stops phone sign-in from being offered, and reports it, when it is not configured" do
    create_phone_switch!(enabled: true)
    expect(OrganizationAccess::Identity::Flags.phone_sign_in_offered?).to be(true)
    allow(described_class).to receive(:trusted).and_return(nil)
    expect(OrganizationAccess::Identity::Flags.phone_sign_in_offered?).to be(false)
    expect(Rails.error).to receive(:report).with(described_class::Misconfigured, any_args)
    described_class.report_misconfiguration
  end
end
