require "rails_helper"

# Code validity per channel (2026-12-21): WhatsApp codes live 10 minutes — the
# fixed expiry the approved Meta authentication template prints — while SMS (5)
# and email (10; sign_in 5) keep their own windows. The expiry a user is told
# always equals the code's real expiry.
RSpec.describe "Verification OTP validity per channel" do
  include ActiveJob::TestHelper

  let(:phone) { "+201012345678" }
  let(:email) { "someone@example.com" }
  let(:user)  { create(:user) }
  let(:fake)  { Messaging::Adapters::Fake }

  before { travel_to(Time.zone.local(2026, 12, 21, 9, 0, 0)) }

  def issue(purpose: "contact_verification", channel: nil, destination: phone, locale: "en")
    perform_enqueued_jobs do
      Verification.issue(purpose: purpose, channel: channel, destination: destination, locale: locale, subject: user)
    end.record
  end

  def challenge_for(handle) = Verification::Challenge.find_by!(public_id: handle.public_id)
  def verify(handle, code) = Verification.verify(public_id: handle.public_id, purpose: handle.purpose, otp_code: code)

  describe Verification::Policy do
    it "gives WhatsApp 10 minutes for every purpose, sign-in included" do
      Verification::Challenge::PURPOSES.each do |purpose|
        expect(described_class.validity("whatsapp", purpose)).to eq(10.minutes), purpose
      end
    end

    it "leaves SMS at 5 minutes and email at 10 minutes, with email sign-in at 5 minutes" do
      Verification::Challenge::PURPOSES.each do |purpose|
        expect(described_class.validity("sms", purpose)).to eq(5.minutes), purpose
        expect(described_class.validity("email", purpose)).to eq(purpose == "sign_in" ? 5.minutes : 10.minutes), purpose
      end
      expect(described_class.validity("whatsapp")).to eq(10.minutes)
    end

    it "keeps the challenge lifetime above all cooldowns plus the longest validity" do
      longest = described_class::VALIDITY.values.max
      expect(described_class::CHALLENGE_LIFETIME).to be > described_class::RESEND_COOLDOWNS.sum + longest
    end
  end

  describe "WhatsApp" do
    { "en" => "valid for 10 minutes", "ar" => "10" }.each do |locale, expiry_text|
      it "issues a 10-minute code and states 10 minutes (#{locale})" do
        handle = issue(locale: locale)
        expect(handle.channel).to eq("whatsapp")
        expect(handle.expires_at).to eq(Time.current + 10.minutes)

        message = fake.last_to(phone)
        expect(message.channel).to eq("whatsapp")
        expect(message.variables[:minutes]).to eq(10)
        expect(message.body).to include(expiry_text)
        expect(challenge_for(handle).code_expires_at).to eq(Time.current + 10.minutes)
      end
    end

    # Queue delay (TQ-4: a code's window starts when the job generates it): the
    # expiry answered at issue is an estimate that is never LATER than the code's
    # real expiry, and every later read returns the stored, authoritative value.
    it "never answers an expiry later than the stored one when the job runs late" do
      handle = Verification.issue(purpose: "contact_verification", destination: phone, locale: "en", subject: user).record
      expect(handle.expires_at).to eq(Time.current + 10.minutes)

      travel(20.seconds)
      perform_enqueued_jobs
      stored = challenge_for(handle).code_expires_at
      expect(stored).to eq(Time.current + 10.minutes)
      expect(handle.expires_at).to be <= stored
      expect(Verification.handle(public_id: handle.public_id, purpose: handle.purpose).expires_at).to eq(stored)
    end

    it "refuses the code after 10 minutes" do
      handle = issue
      code = otp_code_sent_to(phone)

      travel(10.minutes + 1.second)
      expect(verify(handle, code).error).to eq(:expired)
    end

    it "still accepts the code after the old 5-minute window" do
      handle = issue
      travel(9.minutes + 59.seconds)
      expect(verify(handle, otp_code_sent_to(phone))).to be_ok
    end
  end

  describe "standalone SMS stays at 5 minutes" do
    it "when requested explicitly" do
      handle = issue(channel: "sms")
      expect(handle.expires_at).to eq(Time.current + 5.minutes)
      expect(fake.last_to(phone).variables[:minutes]).to eq(5)
    end

    it "when WhatsApp is unavailable at the start (the answer already shows the SMS window)" do
      Messaging::ChannelState.for!("whatsapp").update!(state: "open", reason: "manual", reopen_at: 1.hour.from_now)
      handle = issue
      expect(challenge_for(handle).delivery_channel).to eq("sms")
      expect(handle.expires_at).to eq(Time.current + 5.minutes)
      expect(fake.last_to(phone).variables[:minutes]).to eq(5)
    end
  end

  # Owner decision 2026-12-21: WhatsApp rejects at once → the SAME code goes by
  # SMS with its original 10-minute expiry untouched, and the SMS says 10.
  describe "same-code SMS fallback after an immediate WhatsApp rejection" do
    before { fake.fail_next!(retryable: false, failure_kind: :recipient, error_code: "not_on_whatsapp") }

    { "en" => "Valid for 10 minutes", "ar" => "10" }.each do |locale, expiry_text|
      it "keeps the 10-minute expiry and states 10 minutes (#{locale})" do
        handle = issue(locale: locale)

        sms = fake.last_to(phone)
        expect(sms.channel).to eq("sms")
        expect(sms.variables[:minutes]).to eq(10)
        expect(sms.body).to include(expiry_text)
        expect(fake.inbox.map(&:channel)).to eq(%w[sms]) # the rejected WhatsApp attempt delivered nothing

        challenge = challenge_for(handle)
        expect(challenge).to have_attributes(delivery_channel: "sms", code_expires_at: Time.current + 10.minutes)
        expect(challenge.code_expires_at - challenge.code_issued_at).to eq(10.minutes)
      end
    end

    it "keeps the expires_at the app was given exact, at issue and on every later read" do
      handle = issue
      expect(handle.expires_at).to eq(Time.current + 10.minutes)
      expect(challenge_for(handle).code_expires_at).to eq(handle.expires_at)
      expect(Verification.handle(public_id: handle.public_id, purpose: handle.purpose).expires_at).to eq(handle.expires_at)
    end

    it "accepts the SMS code past the SMS window, up to the 10 minutes it states" do
      handle = issue
      travel(9.minutes + 59.seconds)
      expect(verify(handle, otp_code_sent_to(phone))).to be_ok
    end

    it "refuses the SMS code after the 10 minutes it states" do
      handle = issue
      travel(10.minutes + 1.second)
      expect(verify(handle, otp_code_sent_to(phone)).error).to eq(:expired)
    end

    it "is not changed by a stale re-run of the delivery job or a later delivery callback" do
      handle = issue
      challenge = challenge_for(handle)
      expires_at = challenge.code_expires_at

      travel(2.minutes)
      perform_enqueued_jobs { Verification::DeliverCodeJob.perform_now(challenge.id) }
      expect(fake.inbox.size).to eq(1)
      expect(challenge.reload.code_expires_at).to eq(expires_at)

      sms_delivery = Messaging::Delivery.find(challenge.last_delivery_id)
      payload = fake.signed_callback([ { id: SecureRandom.uuid, message_id: sms_delivery.provider_message_id,
                                         status: "delivered", occurred_at: Time.current.iso8601 } ])
      perform_enqueued_jobs { Messaging::StatusCallbacks.ingest(adapter_name: "fake", **payload) }
      expect(challenge.reload).to have_attributes(delivery_state: "delivered", code_expires_at: expires_at)
    end
  end

  # Late WhatsApp failure (Meta status callback) or WhatsApp retries exhausted:
  # the SAME challenge (same public id / challenge token) gets a NEW code by SMS
  # under the standalone SMS policy (5 minutes); the WhatsApp code is dead.
  describe "replacement SMS code after a late WhatsApp failure" do
    let(:whatsapp_code) { "111111" }
    let(:sms_code)      { "222222" }

    before { allow(Verification::Codes).to receive(:generate).and_return(whatsapp_code, sms_code) }

    # A Meta-style status callback for the challenge's (only) WhatsApp delivery.
    def whatsapp_callback(status:, id: SecureRandom.uuid)
      delivery = Messaging::Delivery.where(channel: "whatsapp").sole
      payload = fake.signed_callback([ { id: id, message_id: delivery.provider_message_id, status: status,
                                         failure_kind: (status == "failed" ? "recipient" : nil),
                                         occurred_at: Time.current.iso8601 } ])
      perform_enqueued_jobs { Messaging::StatusCallbacks.ingest(adapter_name: "fake", **payload) }
    end

    def fail_whatsapp_late(handle)
      travel(1.minute)
      whatsapp_callback(status: "failed")
    end

    it "keeps one challenge, kills the WhatsApp code and sends a different SMS code valid 5 minutes" do
      handle = issue
      expect(otp_code_sent_to(phone)).to eq(whatsapp_code)
      fail_whatsapp_late(handle)

      expect(Verification::Challenge.where(public_id: handle.public_id).count).to eq(1)
      sms = fake.last_to(phone)
      expect(sms).to have_attributes(channel: "sms")
      expect(sms.variables).to include(code: sms_code, minutes: 5)
      challenge = challenge_for(handle)
      expect(challenge).to have_attributes(delivery_channel: "sms", delivery_state: "submitted",
                                           code_issued_at: Time.current, code_expires_at: Time.current + 5.minutes)

      expect(verify(handle, whatsapp_code).error).to eq(:invalid)
      expect(verify(handle, sms_code)).to be_ok
    end

    it "reports the replacement's current expiry and channel on every server-side read" do
      handle = issue
      fail_whatsapp_late(handle)

      current = Verification.handle(public_id: handle.public_id, purpose: handle.purpose)
      expect(current).to have_attributes(delivery_channel: "sms", delivery_state: "submitted",
                                         expires_at: Time.current + 5.minutes)
    end

    it "is not modified by a stale delivery job or by late, duplicate or out-of-order WhatsApp callbacks" do
      handle = issue
      fail_whatsapp_late(handle)
      challenge = challenge_for(handle)
      snapshot = challenge.attributes.slice("code_digest", "code_issued_at", "code_expires_at", "delivery_channel",
                                            "last_delivery_id", "deliveries_count", "fallback_at")

      travel(30.seconds)
      Verification::DeliverCodeJob.perform_now(challenge.id) # stale re-run
      whatsapp_callback(status: "failed")    # duplicate failure, new event id
      whatsapp_callback(status: "delivered") # out of order
      whatsapp_callback(status: "read")

      expect(challenge.reload.attributes.slice(*snapshot.keys)).to eq(snapshot)
      expect(fake.inbox.count { |m| m.channel == "sms" }).to eq(1)
      expect(Messaging::Delivery.where(channel: "sms").count).to eq(1)
      expect(verify(handle, sms_code)).to be_ok
    end

    it "uses the same 5-minute SMS policy when WhatsApp retries are exhausted" do
      fake.fail_next!(3, retryable: true) # first try + 2 retries, all transient
      handle = issue

      sms = fake.last_to(phone)
      expect(sms.channel).to eq("sms")
      expect(sms.variables[:minutes]).to eq(5)
      challenge = challenge_for(handle)
      expect(challenge).to have_attributes(delivery_channel: "sms", fallback_reason: "whatsapp_transient")
      expect(challenge.code_expires_at - challenge.code_issued_at).to eq(5.minutes)
    end
  end

  describe "email keeps its own validity" do
    it "10 minutes for other purposes" do
      handle = issue(channel: "email", destination: email)
      expect(handle.expires_at).to eq(Time.current + 10.minutes)
      expect(fake.last_to(email).variables[:minutes]).to eq(10)
    end

    it "5 minutes for sign-in" do
      handle = issue(purpose: "sign_in", channel: "email", destination: email)
      expect(handle.expires_at).to eq(Time.current + 5.minutes)
      expect(fake.last_to(email).variables[:minutes]).to eq(5)
    end
  end
end
