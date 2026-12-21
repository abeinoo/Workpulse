require "rails_helper"

# Messaging is Infrastructure (docs/architecture/otp_verification_architecture.md §3):
# provider-independent delivery that knows channels, adapters, templates, budgets
# and failures — never a domain model and never what a message is for.
RSpec.describe "Messaging boundary" do
  files = Dir[Rails.root.join("app/{services,models,jobs,mailers}/messaging{.rb,/**/*.rb}")].sort
  domain_constants = /\b(User|Business|Branch|PermissionRole|EmployeeDataRequest|RegistrationRequest|PhoneNumber|OrganizationAccess|Workforce|Verification)\b/
  otp_vocabulary   = /\b(otp|one[- ]time|verification|challenge|activation|recovery)\b/i

  it "has files to check" do
    expect(files).not_to be_empty
  end

  files.each do |file|
    relative = file.delete_prefix("#{Rails.root}/")
    code = File.readlines(file).reject { |line| line.strip.start_with?("#") }.join

    it "#{relative} references no domain constant" do
      expect(code.scan(domain_constants).flatten).to be_empty
    end

    it "#{relative} has no OTP vocabulary in code" do
      expect(code.scan(otp_vocabulary).flatten).to be_empty
    end
  end

  it "has no logging adapter (owner decision: a message must never be printed or logged)" do
    # meta_whatsapp: Meta WhatsApp Cloud API (owner decision D1, 2026-12-17) — selected by no channel.
    expect(Messaging::Adapters::REGISTRY.keys).to contain_exactly("fake", "email", "meta_whatsapp")
    adapter_code = Dir[Rails.root.join("app/services/messaging/adapters/*.rb")].map { |f| File.read(f) }.join
    expect(adapter_code).not_to match(/Rails\.logger|logger\.(info|debug|warn|error)|\bputs\b|\bp\(/)
  end

  it "keeps every channel off and non-live in production, except email (3asb email sign-in, owner-approved)" do
    production = YAML.load_file(Rails.root.join("config/messaging.yml"), aliases: true)
    shared     = production.fetch("shared").fetch("channels")
    overrides  = production.fetch("production", {}).fetch("channels", {}) rescue {}
    Messaging::CHANNELS.each do |channel|
      settings = shared.fetch(channel).merge(overrides.fetch(channel, {}))
      expected = channel == "email"
      expect(settings["enabled"]).to be(expected), "#{channel} enabled in production must be #{expected}"
      expect(settings["live"]).to be(expected), "#{channel} live in production must be #{expected}"
    end
  end
end
