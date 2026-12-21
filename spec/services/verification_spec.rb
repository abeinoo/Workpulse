require "rails_helper"

RSpec.describe Verification do
  include ActiveJob::TestHelper

  let(:phone) { "+201012345678" }
  let(:email) { "staff@example.com" }
  let(:user)  { create(:user) }

  # Whole-second clock: `travel` drops sub-second precision.
  before { travel_to(Time.zone.local(2026, 12, 10, 9, 0, 0)) }

  def issue(destination: phone, channel: "sms", purpose: "password_recovery", **opts)
    result = perform_enqueued_jobs do
      described_class.issue(purpose: purpose, channel: channel, destination: destination, locale: "en",
                            subject: opts.fetch(:subject, user), **opts.except(:subject))
    end
    result
  end

  def verify(handle, code, purpose: "password_recovery")
    described_class.verify(public_id: handle.public_id, purpose: purpose, otp_code: code)
  end

  def resend(handle, channel: nil, purpose: "password_recovery")
    perform_enqueued_jobs { described_class.resend(public_id: handle.public_id, purpose: purpose, channel: channel) }
  end

  def wrong(code) = code == "000000" ? "111111" : "000000"

  describe ".issue" do
    it "creates a pending challenge, delivers a 6-digit code and returns a handle without it" do
      result = issue
      expect(result).to be_ok
      code = otp_code_sent_to(phone)
      expect(code).to match(/\A\d{6}\z/)
      expect(result.record.to_h.values.map(&:to_s)).not_to include(code)
      expect(result.record.destination_hint).to eq("••••••78")
      challenge = Verification::Challenge.last
      expect(challenge).to have_attributes(status: "pending", purpose: "password_recovery", channel: "sms",
                                           subject: user, decoy: false)
      expect(challenge.code_digest).to be_present
      expect(challenge.code_digest).not_to include(code)
    end

    it "stores the destination encrypted and keeps the email hint masked" do
      result = issue(destination: email, channel: "email")
      expect(result.record.destination_hint).to eq("s•••@example.com")
      raw = Verification::Challenge.connection.select_value(
        "SELECT destination FROM verification_challenges WHERE public_id = '#{result.record.public_id}'"
      )
      expect(raw).to be_present
      expect(raw).not_to include(email)
      expect(Verification::Challenge.last.destination).to eq(email)
    end

    it "refuses a destination that does not match the channel kind or is not deliverable" do
      expect(issue(destination: email, channel: "sms").error).to eq(:invalid_destination)
      expect(issue(destination: phone, channel: "email").error).to eq(:invalid_destination)
      expect(issue(destination: "+14155550100").error).to eq(:invalid_destination) # country not allowed
      expect(Verification::Challenge.count).to eq(0)
    end

    it "refuses an unavailable channel" do
      allow(Messaging).to receive(:available?).and_return(false)
      expect(issue.error).to eq(:channel_unavailable)
    end

    it "supersedes the previous pending challenge for the same purpose and destination" do
      first  = issue.record
      second = issue.record
      expect(Verification::Challenge.find_by(public_id: first.public_id))
        .to have_attributes(status: "cancelled", cancel_reason: "superseded", destination: nil)
      expect(Verification::Challenge.find_by(public_id: second.public_id).status).to eq("pending")
    end

    it "keeps purposes independent for the same destination" do
      recovery   = issue.record
      activation = issue(purpose: "account_activation").record
      expect(Verification::Challenge.find_by(public_id: recovery.public_id).status).to eq("pending")
      expect(Verification::Challenge.find_by(public_id: activation.public_id).status).to eq("pending")
    end
  end

  describe ".verify" do
    it "accepts the delivered code once and returns an in-memory proof" do
      handle = issue.record
      result = verify(handle, otp_code_sent_to(phone))
      expect(result).to be_ok
      expect(result.record).to be_a(Verification::Proof)
      expect(result.record).to have_attributes(purpose: "password_recovery", subject_type: "User", subject_id: user.id,
                                               destination_digest: Messaging.destination_digest(phone))
      expect(Verification::Challenge.last.status).to eq("verified")
    end

    it "accepts Arabic-Indic digits" do
      handle = issue.record
      arabic = otp_code_sent_to(phone).tr("0123456789", "٠١٢٣٤٥٦٧٨٩")
      expect(verify(handle, arabic)).to be_ok
    end

    it "rejects a wrong code and counts the attempt" do
      handle = issue.record
      expect(verify(handle, wrong(otp_code_sent_to(phone))).error).to eq(:invalid)
      expect(Verification::Challenge.last.attempts_count).to eq(1)
    end

    it "rejects replay of an already verified code" do
      handle = issue.record
      code = otp_code_sent_to(phone)
      expect(verify(handle, code)).to be_ok
      expect(verify(handle, code).error).to eq(:invalid)
    end

    it "is purpose-bound" do
      handle = issue.record
      expect(verify(handle, otp_code_sent_to(phone), purpose: "account_activation").error).to eq(:not_found)
    end

    it "rejects an expired code (5 minutes for SMS) without counting an attempt where existence is not hidden" do
      handle = issue(purpose: "contact_verification").record
      code = otp_code_sent_to(phone)
      travel 5.minutes + 1.second do
        expect(verify(handle, code, purpose: "contact_verification").error).to eq(:expired)
      end
      expect(Verification::Challenge.last.attempts_count).to eq(0)
    end

    it "answers an expired recovery code (even the right one) exactly like a wrong code, counted" do
      handle = issue.record
      code = otp_code_sent_to(phone)
      travel 5.minutes + 1.second do
        expect(verify(handle, code).error).to eq(:invalid)
      end
      expect(Verification::Challenge.last).to have_attributes(attempts_count: 1, status: "pending")
    end

    it "gives email codes 10 minutes" do
      handle = issue(destination: email, channel: "email").record
      code = otp_code_sent_to(email)
      travel 9.minutes do
        expect(verify(handle, code)).to be_ok
      end
    end

    it "locks after 5 wrong attempts counted across resends" do
      handle = issue.record
      2.times { verify(handle, wrong(otp_code_sent_to(phone))) }
      travel 61.seconds
      resend(handle)
      code = otp_code_sent_to(phone)
      2.times { expect(verify(handle, wrong(code)).error).to eq(:invalid) }
      expect(verify(handle, wrong(code)).error).to eq(:locked)
      expect(verify(handle, code).error).to eq(:locked)
      expect(Verification::Challenge.last).to have_attributes(status: "locked", destination: nil)
    end

    it "refuses everything past the 30-minute challenge lifetime" do
      handle = issue.record
      code = otp_code_sent_to(phone)
      travel 31.minutes do
        expect(verify(handle, code).error).to eq(:expired)
        expect(resend(handle).error).to eq(:not_found)
      end
    end

    it "never matches malformed input" do
      handle = issue.record
      [ nil, "", "12345", "1234567", "abcdef" ].each { |bad| expect(verify(handle, bad)).not_to be_ok }
    end
  end

  describe ".resend" do
    it "enforces the 60 / 120 / 300 second cooldowns and at most 3 resends" do
      handle = issue.record
      result = resend(handle)
      expect(result.error).to eq(:cooldown)
      expect(result.retry_after).to be_between(59, 60)

      travel 60.seconds
      expect(resend(handle)).to be_ok
      travel 119.seconds
      expect(resend(handle).error).to eq(:cooldown)
      travel 1.second
      expect(resend(handle)).to be_ok
      travel 299.seconds
      expect(resend(handle).error).to eq(:cooldown)
      travel 1.second
      third = resend(handle)
      expect(third).to be_ok
      expect(third.record.resends_remaining).to eq(0)
      travel 10.minutes
      expect(resend(handle).error).to eq(:resend_limit)
    end

    it "issues a fresh code with a full validity window and invalidates the previous one (TQ-4, D8)" do
      handle = issue.record
      old_code = otp_code_sent_to(phone)
      travel 4.minutes
      resend(handle)
      new_code = otp_codes_sent_to(phone).last
      expect(verify(handle, old_code).error).to eq(:invalid) unless old_code == new_code
      travel 4.minutes do # 8 minutes after the first code, 4 after the new one
        expect(verify(handle, new_code)).to be_ok
      end
    end

    it "switches channel within the same identifier kind, as a resend (D8)" do
      handle = issue.record
      old_code = otp_code_sent_to(phone)
      travel 61.seconds
      result = resend(handle, channel: "whatsapp")
      expect(result).to be_ok
      expect(result.record.channel).to eq("whatsapp")
      expect(result.record.resends_remaining).to eq(2)
      expect(Messaging::Adapters::Fake.inbox.last.channel).to eq("whatsapp")
      new_code = otp_codes_sent_to(phone).last
      expect(verify(handle, old_code).error).to eq(:invalid) unless old_code == new_code
      expect(verify(handle, new_code)).to be_ok
    end

    it "refuses a switch to another identifier kind" do
      handle = issue.record
      travel 61.seconds
      expect(resend(handle, channel: "email").error).to eq(:invalid_channel)
    end

    it "does not resend a verified challenge" do
      handle = issue.record
      verify(handle, otp_code_sent_to(phone))
      travel 61.seconds
      expect(resend(handle).error).to eq(:not_found)
    end
  end

  describe ".consume!" do
    def proof_for(purpose: "password_recovery")
      handle = issue(purpose: purpose).record
      verify(handle, otp_code_sent_to(phone), purpose: purpose).record
    end

    it "consumes a proof once inside a transaction and returns the destination" do
      proof = proof_for
      destination = ActiveRecord::Base.transaction { described_class.consume!(proof, purpose: "password_recovery") }
      expect(destination).to eq(phone)
      expect(Verification::Challenge.last).to have_attributes(status: "consumed", destination: nil)
      expect {
        ActiveRecord::Base.transaction { described_class.consume!(proof, purpose: "password_recovery") }
      }.to raise_error(Verification::NotConsumable)
    end

    it "refuses another purpose" do
      proof = proof_for
      expect {
        ActiveRecord::Base.transaction { described_class.consume!(proof, purpose: "account_activation") }
      }.to raise_error(Verification::NotConsumable)
    end

    it "refuses a proof older than its 10-minute lifetime" do
      proof = proof_for
      travel 11.minutes do
        expect {
          ActiveRecord::Base.transaction { described_class.consume!(proof, purpose: "password_recovery") }
        }.to raise_error(Verification::NotConsumable)
      end
    end

    it "refuses a proof whose challenge was cancelled (D16)" do
      proof = proof_for
      described_class.cancel_for_subject!(user, reason: :deactivated)
      expect {
        ActiveRecord::Base.transaction { described_class.consume!(proof, purpose: "password_recovery") }
      }.to raise_error(Verification::NotConsumable)
    end
  end

  describe ".cancel_for_subject!" do
    it "cancels the subject's open challenges only" do
      mine   = issue.record
      other  = issue(destination: "+201099999999", subject: create(:user)).record
      described_class.cancel_for_subject!(user, reason: :contact_changed)
      expect(Verification::Challenge.find_by(public_id: mine.public_id))
        .to have_attributes(status: "cancelled", cancel_reason: "contact_changed", destination: nil)
      expect(Verification::Challenge.find_by(public_id: other.public_id).status).to eq("pending")
      expect(verify(mine, otp_code_sent_to(phone)).error).to eq(:invalid)
    end
  end

  describe "decoys" do
    def decoy
      issue(subject: nil, decoy: true).record
    end

    it "returns the same handle shape and is never delivered" do
      real = issue.record
      fake = decoy
      expect(fake.to_h.keys).to eq(real.to_h.keys)
      expect(fake.destination_hint).to eq(real.destination_hint)
      expect(Messaging::Adapters::Fake.inbox.size).to eq(1)
      expect(Verification::Challenge.find_by(public_id: fake.public_id)).to have_attributes(decoy: true, destination: nil)
    end

    it "never verifies, and locks after 5 attempts exactly like a real challenge" do
      handle = decoy
      4.times { expect(verify(handle, "123456").error).to eq(:invalid) }
      expect(verify(handle, "123456").error).to eq(:locked)
    end

    it "follows the same resend cooldowns and limit" do
      handle = decoy
      expect(resend(handle).error).to eq(:cooldown)
      travel 60.seconds
      expect(resend(handle)).to be_ok
      expect(Messaging::Adapters::Fake.inbox).to be_empty
    end
  end
end
