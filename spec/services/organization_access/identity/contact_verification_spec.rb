require "rails_helper"

RSpec.describe OrganizationAccess::Identity::ContactVerification do
  include ActiveJob::TestHelper

  let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :contact_verification) }
  let(:user) { create(:user, business: business, phone_number: "01012345678", email: "a@example.com") }

  def start(kind: :phone_number, channel: "sms", as: user)
    perform_enqueued_jobs { described_class.start(user: as, kind: kind, channel: channel) }
  end

  def confirm(handle, code, as: user)
    described_class.confirm(user: as, public_id: handle.public_id, otp_code: code)
  end

  it "verifies a stored phone number and audits it without the number" do
    handle = start.record
    result = confirm(handle, otp_code_sent_to("+201012345678"))
    expect(result).to be_ok
    expect(user.reload).to have_attributes(phone_number_status: "verified")
    expect(user.phone_number_verified_at).to be_present
    audit = AuditLog.find_by(action: "contact_verified", auditable: user)
    expect(audit.actor).to eq(user)
    expect(audit.metadata.to_s).not_to include("1012345678")
  end

  it "verifies an email by email" do
    handle = start(kind: :email, channel: "email").record
    expect(confirm(handle, otp_code_sent_to("a@example.com"))).to be_ok
    expect(user.reload.email_status).to eq("verified")
    expect(user.phone_number_status).to eq("unverified")
  end

  it "is unavailable while the business flow is off" do
    other = create(:user, business: create(:business, phone_country: "EG"), phone_number: "01055555555")
    expect(described_class.start(user: other, kind: :phone_number, channel: "sms").error).to eq(:unavailable)
  end

  it "refuses an already verified contact, a blank one and a mismatched channel" do
    user.update_columns(email_status: "verified")
    expect(start(kind: :email, channel: "email").error).to eq(:already_verified)
    user.update!(email: nil)
    expect(start(kind: :email, channel: "email").error).to eq(:blank_contact)
    expect(start(kind: :phone_number, channel: "email").error).to eq(:invalid_channel)
  end

  it "cannot deliver to a national number when the business has no phone country" do
    business.update!(phone_country: nil)
    expect(start.error).to eq(:undeliverable)
  end

  it "refuses another user's challenge" do
    handle = start.record
    intruder = create(:user, business: business)
    expect(confirm(handle, otp_code_sent_to("+201012345678"), as: intruder).error).to eq(:not_found)
    expect(user.reload.phone_number_status).to eq("unverified")
  end

  it "fails when the contact changed during verification (D16)" do
    handle = start.record
    code = otp_code_sent_to("+201012345678")
    user.update!(phone_number: "01099999999")
    expect(confirm(handle, code)).not_to be_ok
    expect(user.reload.phone_number_status).to eq("unverified")
  end

  it "fails when the account was deactivated during verification (D16)" do
    handle = start.record
    code = otp_code_sent_to("+201012345678")
    user.update!(active: false)
    expect(confirm(handle, code)).not_to be_ok
  end

  it "re-checks the current value even if a cancellation was missed (backstop §10.3)" do
    handle = start.record
    code = otp_code_sent_to("+201012345678")
    user.update_columns(phone_number: "01099999999") # raw write: no hook ran
    expect(confirm(handle, code).error).to eq(:invalid)
    expect(user.reload.phone_number_status).not_to eq("verified")
  end

  it "rejects a replayed code" do
    handle = start.record
    code = otp_code_sent_to("+201012345678")
    expect(confirm(handle, code)).to be_ok
    expect(confirm(handle, code)).not_to be_ok
  end
end
