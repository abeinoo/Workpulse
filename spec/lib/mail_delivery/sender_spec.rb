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

  it "is the only place the code or configuration spells out the sender" do
    files = Dir[Rails.root.join("{app,config,lib}/**/*.{rb,yml,erb,rake}")].reject { |f| f.end_with?("lib/mail_delivery/sender.rb") }
    offenders = files.select { |f| File.read(f).match?(/no-reply@3asb\.com|3asb Authentication/) }
    expect(offenders.map { |f| f.delete_prefix("#{Rails.root}/") }).to be_empty
  end
end
