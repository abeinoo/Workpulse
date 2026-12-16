require "rails_helper"

RSpec.describe OrganizationAccess::Identity::ActivationFlow do
  include ActiveJob::TestHelper

  let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :account_activation) }
  let!(:pending) do
    create(:user, :unregistered, business: business, phone_number: "01012345678", email: "pending@example.com")
  end
  let(:flow) { described_class.new }

  def start(identifier = "01012345678", channel: "sms")
    perform_enqueued_jobs { flow.start(identifier: identifier, channel: channel) }
  end

  def activate_until_grant(identifier = "01012345678", destination: "+201012345678", channel: "sms")
    handle = start(identifier, channel: channel).record
    flow.verify(public_id: handle.public_id, otp_code: otp_code_sent_to(destination))
  end

  it "activates a pending account end to end and verifies the contact used" do
    grant = activate_until_grant
    expect(grant).to be_ok
    expect(pending.reload.phone_number_status).to eq("verified")
    expect(pending.email_status).to eq("unverified")

    result = flow.complete(grant: grant.record, password: "secret-pass-1", password_confirmation: "secret-pass-1")
    expect(result).to be_ok
    expect(pending.reload.valid_password?("secret-pass-1")).to be(true)
    audit = AuditLog.find_by(action: "account_activated", auditable: pending)
    expect(audit.actor).to eq(pending)
    expect(audit.metadata["method"]).to eq("otp")
  end

  it "activates by email" do
    grant = activate_until_grant("Pending@Example.com", destination: "pending@example.com", channel: "email")
    expect(grant).to be_ok
    expect(pending.reload.email_status).to eq("verified")
  end

  it "makes the grant single-use" do
    grant = activate_until_grant.record
    expect(flow.complete(grant: grant, password: "secret-pass-1", password_confirmation: "secret-pass-1")).to be_ok
    expect(flow.complete(grant: grant, password: "other-pass-2", password_confirmation: "other-pass-2").error).to eq(:grant_invalid)
    expect(pending.reload.valid_password?("secret-pass-1")).to be(true)
  end

  it "expires the grant after 10 minutes" do
    grant = activate_until_grant.record
    travel 11.minutes do
      expect(flow.complete(grant: grant, password: "secret-pass-1", password_confirmation: "secret-pass-1").error).to eq(:grant_invalid)
    end
  end

  it "invalidates the grant on deactivation and on a contact change (D16)" do
    grant = activate_until_grant.record
    pending.update!(active: false)
    expect(flow.complete(grant: grant, password: "secret-pass-1", password_confirmation: "secret-pass-1").error).to eq(:grant_invalid)

    pending.update!(active: true)
    grant = activate_until_grant.record
    pending.update!(email: "new@example.com")
    expect(flow.complete(grant: grant, password: "secret-pass-1", password_confirmation: "secret-pass-1").error).to eq(:grant_invalid)
  end

  it "checks password rules before the grant (answer independent of the account)" do
    result = flow.complete(grant: "garbage", password: "x", password_confirmation: "y")
    expect(result.error).to eq(:password_invalid)
  end

  describe "enumeration parity — decoys" do
    def expect_decoy(identifier, channel: "sms")
      result = start(identifier, channel: channel)
      expect(result).to be_ok
      expect(result.record.to_h.keys).to eq(%i[public_id purpose channel destination_hint expires_at resend_available_at
                                               resends_remaining delivery_state delivery_channel])
      # Anonymous flows never disclose delivery progress (decoy parity).
      expect(result.record.delivery_state).to eq("queued")
      expect(result.record.delivery_channel).to eq(result.record.channel)
      expect(Messaging::Adapters::Fake.inbox).to be_empty
      expect(Verification::Challenge.find_by(public_id: result.record.public_id).decoy).to be(true)
      result
    end

    it "answers an unknown identifier exactly like a real one" do
      real = start.record
      expect(Messaging::Adapters::Fake.inbox.size).to eq(1)
      Messaging::Adapters::Fake.clear!
      fake = expect_decoy("01099999999").record
      expect(fake.destination_hint).to eq(real.destination_hint.sub("78", "99"))
      expect(fake.resends_remaining).to eq(real.resends_remaining)
    end

    it "decoys an account that already has a password" do
      create(:user, business: business, phone_number: "01077777777")
      expect_decoy("01077777777")
    end

    it "decoys an inactive pending account" do
      pending.update!(active: false)
      expect_decoy("01012345678")
    end

    it "decoys a business whose activation flow is off" do
      other = create(:user, :unregistered, business: create(:business, phone_country: "EG"), phone_number: "01066666666")
      expect(other).to be_persisted
      expect_decoy("01066666666")
    end

    it "decoys an eligible account whose contact cannot be delivered to (no business phone country)" do
      business.update!(phone_country: nil)
      expect_decoy("01012345678")
    end

    it "decoys an ambiguous phone number" do
      create(:user, :unregistered, business: business, phone_number: "+201055555555", email: nil)
      create(:user, :unregistered, business: create(:business, phone_country: "EG"), phone_number: "201055555555", email: nil)
      expect_decoy("01055555555")
    end

    it "never verifies a decoy and locks it after 5 attempts like a real challenge" do
      handle = expect_decoy("01099999999").record
      4.times { expect(flow.verify(public_id: handle.public_id, otp_code: "123456").error).to eq(:invalid) }
      expect(flow.verify(public_id: handle.public_id, otp_code: "123456").error).to eq(:locked)
    end
  end

  it "returns only account-independent errors" do
    expect(start("not-a-number").error).to eq(:invalid_destination)
    expect(start("01012345678", channel: "email").error).to eq(:invalid_channel)
    expect(start("a@b.co", channel: "sms").error).to eq(:invalid_channel)
  end

  it "keeps the phone-only claim for businesses still on it, and refuses it once activation is on (D1)" do
    off_business = create(:business)
    claimable = create(:user, :phone_only, :unregistered, business: off_business, phone_number: "01033333333")
    result = Users::RegistrationService.call(phone_number: "01033333333", password: "secret-pass-1", password_confirmation: "secret-pass-1")
    expect(result).to be_success
    expect(claimable.reload.encrypted_password).to be_present

    refused = Users::RegistrationService.call(phone_number: "01012345678", password: "secret-pass-1", password_confirmation: "secret-pass-1")
    expect(refused).not_to be_success
    expect(refused.error).to eq(I18n.t("auth.register.not_available"))
    expect(pending.reload.encrypted_password).to be_blank
  end
end
