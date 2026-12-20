require "rails_helper"

# Passwordless email one-time-code sign-in (docs/architecture/authentication_modernization.md §4).
RSpec.describe OrganizationAccess::Identity::EmailSignIn do
  include ActiveJob::TestHelper

  let(:flow) { described_class.new }
  let(:business) { create(:business) }
  let(:email) { "staff.person@example.com" }
  let!(:user) do
    create(:user, business: business, email: email, password: "secret-pass-1", password_confirmation: "secret-pass-1")
      .tap { |u| u.update_column(:email_status, "legacy") }
  end

  def start(address = email)
    result = nil
    perform_enqueued_jobs { result = flow.start(email: address, locale: "en") }
    result
  end

  def verify(handle, code)
    flow.verify(public_id: handle.public_id, otp_code: code)
  end

  describe "#start" do
    it "sends a 6-digit code to the address, stores only its HMAC and returns no code" do
      handle = start.record
      code = otp_code_sent_to(email)
      expect(code).to match(/\A\d{6}\z/)

      challenge = Verification::Challenge.find_by!(public_id: handle.public_id)
      expect(challenge).to have_attributes(purpose: "sign_in", channel: "email", decoy: false, subject_id: nil)
      expect(challenge.code_digest).to be_present
      expect(challenge.attributes.values.map(&:to_s)).not_to include(code)
      expect(handle.to_h.values.map(&:to_s)).not_to include(code)
    end

    it "keeps the code valid for 5 minutes, with 3 resends and 5 attempts" do
      handle = start.record
      expect(handle.expires_at).to be_within(5.seconds).of(5.minutes.from_now)
      expect(handle.resends_remaining).to eq(3)
      expect(Verification::Policy::MAX_ATTEMPTS).to eq(5)
    end

    it "answers an unknown address exactly like a known one, and delivers to it too" do
      known = start.record
      unknown = start("nobody.here@example.com").record
      expect(unknown.to_h.keys).to eq(known.to_h.keys)
      expect([ unknown.channel, unknown.delivery_channel ]).to eq([ known.channel, known.delivery_channel ])
      expect(otp_code_sent_to("nobody.here@example.com")).to be_present
      expect(User.where(email: "nobody.here@example.com")).to be_empty
    end

    it "never looks an account up before the code is verified" do
      expect(User).not_to receive(:find_by)
      expect(OrganizationAccess::Identity::SignInEligibility).not_to receive(:account_for_email)
      start
    end

    it "normalizes the address consistently (case and surrounding spaces)" do
      handle = start("  Staff.Person@Example.COM ").record
      expect(otp_code_sent_to(email)).to be_present
      expect(verify(handle, otp_code_sent_to(email)).record).to eq(user)
    end

    it "refuses a malformed or over-long address without sending anything" do
      expect(start("not-an-email").error).to eq(:invalid_destination)
      expect(start("#{'a' * 250}@example.com").error).to eq(:invalid_destination)
      expect(Messaging::Adapters::Fake.inbox).to be_empty
    end

    it "does not switch to another channel when email is unavailable" do
      allow(Messaging).to receive(:available?).and_call_original
      allow(Messaging).to receive(:available?).with("email").and_return(false)
      expect(start.error).to eq(:channel_unavailable)
      expect(Messaging::Adapters::Fake.inbox).to be_empty
    end
  end

  describe "#verify" do
    it "signs in an eligible account once, and marks its email verified" do
      handle = start.record
      code = otp_code_sent_to(email)
      result = verify(handle, code)
      expect(result).to be_ok
      expect(result.record).to eq(user)
      expect(user.reload.email_status).to eq("verified")

      expect(verify(handle, code).error).to eq(:invalid) # single use: replay refused
    end

    it "answers no_account for a verified address without an account, creating nothing" do
      handle = start("nobody.here@example.com").record
      expect { expect(verify(handle, otp_code_sent_to("nobody.here@example.com")).error).to eq(:no_account) }
        .not_to change { [ User.count, Business.count, ExternalIdentity.count, RegistrationRequest.count ] }
      expect(Verification::Challenge.find_by(public_id: handle.public_id).status).to eq("consumed")
    end

    it "answers the account outcomes after a valid code only" do
      user.update!(active: false)
      handle = start.record
      expect(verify(handle, otp_code_sent_to(email)).error).to eq(:account_inactive)

      user.update!(active: true)
      user.update_column(:encrypted_password, "")
      handle = start.record
      expect(verify(handle, otp_code_sent_to(email)).error).to eq(:account_pending_activation)

      user.update_columns(encrypted_password: User.new(password: "secret-pass-1").encrypted_password, email_status: "unverified")
      handle = start.record
      expect(verify(handle, otp_code_sent_to(email)).error).to eq(:account_unavailable)
      expect(user.reload.email_status).to eq("unverified")
    end

    it "refuses a wrong, expired or locked code" do
      handle = start.record
      code = otp_code_sent_to(email)
      wrong = code == "000000" ? "111111" : "000000"
      expect(verify(handle, wrong).error).to eq(:invalid)

      travel(5.minutes + 1.second) { expect(verify(handle, code).error).to eq(:expired) }

      handle = start.record
      code = otp_code_sent_to(email)
      wrong = code == "000000" ? "111111" : "000000"
      expect(Array.new(5) { verify(handle, wrong).error }).to eq(%i[invalid invalid invalid invalid locked])
      expect(verify(handle, code).error).to eq(:locked)
    end

    it "refuses a code issued for another purpose (purpose binding)" do
      recovery = nil
      perform_enqueued_jobs do
        recovery = Verification.issue(purpose: "password_recovery", channel: "email", destination: email, locale: "en",
                                      subject: user, business_id: business.id).record
      end
      code = otp_code_sent_to(email)
      expect(flow.verify(public_id: recovery.public_id, otp_code: code).error).to eq(:not_found)
      expect(Verification.verify(public_id: recovery.public_id, purpose: "password_recovery", otp_code: code)).to be_ok
    end

    it "supersedes the previous code when a new one is requested for the same address" do
      first = start.record
      first_code = otp_code_sent_to(email)
      start
      expect(Verification::Challenge.find_by(public_id: first.public_id).status).to eq("cancelled")
      expect(verify(first, first_code).error).to eq(:invalid) # a superseded challenge never verifies
    end

    it "resends with the cooldown and at most 3 times, invalidating the previous code" do
      handle = start.record
      first_code = otp_code_sent_to(email)
      expect(flow.resend(public_id: handle.public_id).error).to eq(:cooldown)

      travel(61.seconds)
      perform_enqueued_jobs { expect(flow.resend(public_id: handle.public_id)).to be_ok }
      second_code = otp_code_sent_to(email)
      expect(verify(handle, first_code).error).to eq(:invalid) unless first_code == second_code

      [ 121, 301 ].each do |wait|
        travel(wait.seconds)
        perform_enqueued_jobs { expect(flow.resend(public_id: handle.public_id)).to be_ok }
      end
      latest_code = otp_code_sent_to(email)
      travel(301.seconds) # past every cooldown (and the latest code's 5 minutes), inside the challenge lifetime
      expect(flow.resend(public_id: handle.public_id).error).to eq(:resend_limit)
      expect(verify(handle, latest_code).error).to eq(:expired)
    end

    it "lets the latest resent code sign in while it is valid" do
      handle = start.record
      travel(61.seconds)
      perform_enqueued_jobs { flow.resend(public_id: handle.public_id) }
      travel(4.minutes)
      expect(verify(handle, otp_code_sent_to(email)).record).to eq(user)
    end

    it "answers account_unavailable, signing no one in, when two accounts match case-insensitively" do
      duplicate = create(:user, business: create(:business), email: "placeholder@example.com")
      User.connection.exec_update("UPDATE users SET email = $1 WHERE id = $2", "spec", [ email.upcase, duplicate.id ])
      handle = start.record
      result = verify(handle, otp_code_sent_to(email))
      expect(result.error).to eq(:account_unavailable)
      expect(result.record).to be_nil
      expect(Verification::Challenge.find_by(public_id: handle.public_id).status).to eq("consumed") # the code was used
      expect(user.reload.email_status).to eq("legacy") # nothing marked verified
    end

    it "refuses an account whose email changed after the code was sent" do
      handle = start.record
      code = otp_code_sent_to(email)
      user.update!(email: "moved@example.com")
      expect(verify(handle, code).error).to eq(:no_account)
    end
  end
end
