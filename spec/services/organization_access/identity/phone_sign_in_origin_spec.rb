require "rails_helper"

# The one trusted web origin (docs/architecture/phone_otp_sign_in.md §8.5.1; T35).
RSpec.describe OrganizationAccess::Identity::PhoneSignInOrigin do
  it "is exactly the approved origin in production, and only while APP_HOST agrees" do
    expect(described_class.trusted(env: "production", host: "workpulse.info")).to eq("https://workpulse.info")
    [ nil, "", "example.com", "www.workpulse.info", "WORKPULSE.INFO", "https://workpulse.info", "workpulse.info:443", "workpulse.info/",
      "*.workpulse.info", ".workpulse.info", "135.181.46.35", "localhost", "workpulse.info " ].each do |host|
      expect(described_class.trusted(env: "production", host: host)).to be_nil, host.inspect
    end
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
