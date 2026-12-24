require "rails_helper"

# Owner-approved OTP channel policy (2026-12-16): WhatsApp by default, automatic
# SMS fallback only on a definitive WhatsApp failure. docs/architecture/otp_channel_fallback.md.
RSpec.describe "Verification channel policy: WhatsApp default, SMS fallback" do
  include ActiveJob::TestHelper

  let(:phone)   { "+201012345678" }
  let(:user)    { create(:user) }
  let(:purpose) { "contact_verification" }
  let(:fake)    { Messaging::Adapters::Fake }

  before { travel_to(Time.zone.local(2026, 12, 16, 9, 0, 0)) }

  def issue(channel: nil, purpose: self.purpose, subject: user)
    perform_enqueued_jobs do
      Verification.issue(purpose: purpose, channel: channel, destination: phone, locale: "en", subject: subject)
    end.record
  end

  def challenge_for(handle) = Verification::Challenge.find_by!(public_id: handle.public_id)
  def current(handle) = Verification.handle(public_id: handle.public_id, purpose: purpose)
  def verify(handle, code) = Verification.verify(public_id: handle.public_id, purpose: purpose, otp_code: code)
  def deliveries = Messaging::Delivery.order(:id)
  def sent_on(channel) = fake.inbox.select { |m| m.channel == channel && m.destination == phone }

  def callback(delivery, status:, failure_kind: nil, id: SecureRandom.uuid, error_code: nil)
    payload = fake.signed_callback([ { id: id, message_id: delivery.provider_message_id, status: status,
                                       failure_kind: failure_kind, error_code: error_code,
                                       occurred_at: Time.current.iso8601 } ])
    perform_enqueued_jobs { Messaging::StatusCallbacks.ingest(adapter_name: "fake", **payload) }
  end

  def breaker_failures(channel) = Messaging::ChannelState.for!(channel).consecutive_failures

  describe "default channel" do
    it "sends by WhatsApp when no channel is requested, and records provider, key and state" do
      handle = issue
      expect(handle.channel).to eq("whatsapp")
      expect(sent_on("whatsapp").size).to eq(1)
      expect(sent_on("sms")).to be_empty

      delivery = deliveries.sole
      expect(delivery).to have_attributes(channel: "whatsapp", status: "sent", provider: "fake", fallback_of_id: nil)
      expect(delivery.provider_message_id).to be_present
      expect(delivery.idempotency_key).to match(/\Aotp-\h{40}\z/)
      expect(sent_on("whatsapp").sole.idempotency_key).to eq(delivery.idempotency_key)
      expect(challenge_for(handle)).to have_attributes(delivery_state: "submitted", delivery_channel: "whatsapp",
                                                       last_delivery_id: delivery.id, fallback_at: nil)
      expect(current(handle).delivery_state).to eq("submitted")
    end

    it "uses SMS directly when WhatsApp is unavailable before the start (never both)" do
      Messaging::ChannelState.for!("whatsapp").update!(state: "open", reason: "manual", reopen_at: 1.hour.from_now)
      handle = issue
      expect(handle.channel).to eq("sms")
      expect(sent_on("sms").size).to eq(1)
      expect(deliveries.pluck(:channel)).to eq(%w[sms])
    end

    it "keeps an explicit SMS request on SMS, with no fallback to WhatsApp" do
      fake.fail_next!(retryable: false, failure_kind: :recipient)
      handle = issue(channel: "sms")
      expect(deliveries.pluck(:channel)).to eq(%w[sms])
      expect(challenge_for(handle).delivery_state).to eq("failed")
      expect(fake.inbox).to be_empty
    end
  end

  describe "successful WhatsApp delivery" do
    it "marks the code delivered on the provider callback and never sends SMS" do
      handle = issue
      code = otp_code_sent_to(phone)
      callback(deliveries.sole, status: "delivered")

      expect(challenge_for(handle).delivery_state).to eq("delivered")
      expect(sent_on("sms")).to be_empty
      expect(verify(handle, code)).to be_ok
    end
  end

  describe "delayed WhatsApp delivery" do
    it "never falls back while WhatsApp is only accepted / pending, however long it takes" do
      handle = issue
      code = otp_code_sent_to(phone)
      callback(deliveries.sole, status: "accepted")
      travel 4.minutes
      perform_enqueued_jobs

      expect(sent_on("sms")).to be_empty
      expect(deliveries.count).to eq(1)
      expect(challenge_for(handle).delivery_state).to eq("submitted")
      expect(verify(handle, code)).to be_ok
    end
  end

  describe "immediate definitive WhatsApp rejection" do
    it "sends the SAME code by SMS in the same job, linked to the failed attempt, without a resend" do
      fake.fail_next!(retryable: false, failure_kind: :recipient, error_code: "not_on_whatsapp")
      handle = issue

      whatsapp, sms = deliveries.to_a
      expect(whatsapp).to have_attributes(channel: "whatsapp", status: "failed", failure_kind: "recipient")
      expect(sms).to have_attributes(channel: "sms", status: "sent", fallback_of_id: whatsapp.id,
                                     fallback_reason: "whatsapp_recipient")
      expect(sms.idempotency_key).to eq("#{whatsapp.idempotency_key}-sms")
      expect(sent_on("sms").size).to eq(1)

      challenge = challenge_for(handle)
      expect(challenge).to have_attributes(channel: "whatsapp", delivery_channel: "sms", delivery_state: "submitted",
                                           resends_count: 0, deliveries_count: 1, last_delivery_id: sms.id)
      expect(challenge.fallback_at).to eq(Time.current)
      expect(current(handle).resends_remaining).to eq(Verification::Policy::MAX_RESENDS)

      proof = verify(handle, otp_code_sent_to(phone))
      expect(proof).to be_ok
      expect(proof.record.channel).to eq("sms")
    end

    it "does not count a recipient-specific failure towards the WhatsApp circuit breaker" do
      fake.fail_next!(retryable: false, failure_kind: :recipient)
      issue
      expect(breaker_failures("whatsapp")).to eq(0)
    end

    it "counts a provider-wide failure towards the WhatsApp circuit breaker (and still falls back)" do
      fake.fail_next!(retryable: false, failure_kind: :provider)
      issue
      expect(breaker_failures("whatsapp")).to eq(1)
      expect(sent_on("sms").size).to eq(1)
    end
  end

  describe "late definitive WhatsApp failure (provider callback)" do
    it "invalidates the WhatsApp code at once and sends a NEW code by SMS on the same challenge" do
      handle = issue
      old_code = otp_code_sent_to(phone)
      whatsapp = deliveries.sole

      callback(whatsapp, status: "failed", failure_kind: "recipient", error_code: "131026")

      sms = deliveries.last
      expect(sms).to have_attributes(channel: "sms", status: "sent", fallback_of_id: whatsapp.id,
                                     fallback_reason: "whatsapp_recipient")
      new_code = sent_on("sms").sole.variables[:code]
      challenge = challenge_for(handle)
      expect(challenge).to have_attributes(delivery_channel: "sms", delivery_state: "submitted", resends_count: 0,
                                           last_delivery_id: sms.id)
      expect(Verification::Challenge.where(public_id: handle.public_id).count).to eq(1)
      expect(breaker_failures("whatsapp")).to eq(0)

      # Never both codes valid: only the SMS code can verify.
      expect(Verification::Codes.matches?(challenge, old_code)).to be(false) unless old_code == new_code
      expect(Verification::Codes.matches?(challenge, new_code)).to be(true)
      expect(verify(handle, new_code)).to be_ok
    end

    it "keeps the old code unusable even before the SMS job runs" do
      handle = issue
      old_code = otp_code_sent_to(phone)
      payload = fake.signed_callback([ { id: "e1", message_id: deliveries.sole.provider_message_id,
                                         status: "failed", failure_kind: "provider" } ])
      Messaging::StatusCallbacks.ingest(adapter_name: "fake", **payload) # job enqueued, not performed

      expect(challenge_for(handle).code_digest).to be_nil
      expect(verify(handle, old_code).error).to eq(:invalid)
      expect(breaker_failures("whatsapp")).to eq(1)
    end
  end

  describe "duplicate and out-of-order callbacks" do
    it "records a repeated callback once and sends a single SMS" do
      issue
      whatsapp = deliveries.sole
      3.times { callback(whatsapp, status: "failed", failure_kind: "recipient", id: "evt-1") }
      callback(whatsapp, status: "failed", failure_kind: "recipient", id: "evt-2") # same outcome, new event id

      expect(sent_on("sms").size).to eq(1)
      expect(Messaging::Delivery.where(fallback_of_id: whatsapp.id).count).to eq(1)
      expect(Messaging::DeliveryEvent.where(delivery: whatsapp).pluck(:provider_event_id)).to contain_exactly("evt-1", "evt-2")
    end

    it "sends one SMS when a second failure callback arrives before the SMS job has run" do
      handle = issue
      whatsapp = deliveries.sole
      %w[evt-a evt-b].each do |id|
        payload = fake.signed_callback([ { id: id, message_id: whatsapp.provider_message_id, status: "failed",
                                           failure_kind: "recipient" } ])
        Messaging::StatusCallbacks.ingest(adapter_name: "fake", **payload) # jobs not performed yet
      end
      perform_enqueued_jobs

      expect(sent_on("sms").size).to eq(1)
      expect(challenge_for(handle)).to have_attributes(delivery_state: "submitted", delivery_channel: "sms")
    end

    it "ignores a late callback for a code that a resend already replaced" do
      handle = issue
      first = deliveries.sole
      travel 61.seconds
      perform_enqueued_jobs { Verification.resend(public_id: handle.public_id, purpose: purpose) }
      callback(first, status: "failed", failure_kind: "recipient")

      expect(sent_on("sms")).to be_empty
      expect(challenge_for(handle).delivery_state).to eq("submitted")
    end

    it "ignores a failure reported after the message was already delivered" do
      handle = issue
      callback(deliveries.sole, status: "delivered", id: "a")
      callback(deliveries.sole, status: "failed", failure_kind: "recipient", id: "b")
      expect(sent_on("sms")).to be_empty
      expect(challenge_for(handle).delivery_state).to eq("delivered")
    end
  end

  describe "idempotency" do
    it "never calls the provider twice for one idempotency key" do
      2.times do
        Messaging.deliver(channel: "sms", destination: phone, template: "verification_code", category: "verification",
                          variables: { code: "123456", minutes: 5 }, idempotency_key: "otp-same-key")
      end
      expect(fake.inbox.size).to eq(1)
      expect(Messaging::Delivery.where(idempotency_key: "otp-same-key").count).to eq(1)
    end

    it "does not deliver again when the job runs twice for the same code" do
      handle = issue
      Verification::DeliverCodeJob.perform_now(challenge_for(handle).id)
      expect(fake.inbox.size).to eq(1)
    end

    it "does not deliver again when a fallback job is re-run" do
      fake.fail_next!(retryable: false, failure_kind: :recipient)
      handle = issue
      Verification::DeliverCodeJob.perform_now(challenge_for(handle).id)
      expect(sent_on("sms").size).to eq(1)
      expect(deliveries.count).to eq(2)
    end
  end

  describe "both channels fail" do
    it "fails safely with no valid code and allows a controlled resend" do
      fake.fail_next!(2, retryable: false, failure_kind: :recipient)
      handle = issue

      expect(deliveries.pluck(:channel, :status)).to eq([ %w[whatsapp failed], %w[sms failed] ])
      challenge = challenge_for(handle)
      expect(challenge).to have_attributes(delivery_state: "failed", code_digest: nil, status: "pending")
      expect(current(handle).delivery_state).to eq("failed")

      # Controlled retry: the normal resend rules (cooldown, max 3) apply.
      expect(Verification.resend(public_id: handle.public_id, purpose: purpose).error).to eq(:cooldown)
      travel 61.seconds
      retried = perform_enqueued_jobs { Verification.resend(public_id: handle.public_id, purpose: purpose) }
      expect(retried).to be_ok
      expect(retried.record.resends_remaining).to eq(2)
      expect(sent_on("whatsapp").size).to eq(1)
      expect(verify(handle, otp_code_sent_to(phone))).to be_ok
    end

    it "fails safely when the SMS fallback after a late WhatsApp failure also fails" do
      handle = issue
      fake.fail_next!(retryable: false, failure_kind: :provider)
      callback(deliveries.sole, status: "failed", failure_kind: "recipient")

      expect(challenge_for(handle)).to have_attributes(delivery_state: "failed", code_digest: nil)
      expect(Messaging::Delivery.where(channel: "sms").count).to eq(1)
    end

    it "retries a transient WhatsApp failure on WhatsApp first, then falls back to SMS once" do
      fake.fail_next!(3, retryable: true) # three transient WhatsApp failures (first try + 2 retries)
      handle = issue
      expect(deliveries.pluck(:channel)).to eq(%w[whatsapp whatsapp whatsapp sms])
      expect(sent_on("sms").size).to eq(1)
      expect(challenge_for(handle)).to have_attributes(delivery_channel: "sms", delivery_state: "submitted",
                                                       fallback_reason: "whatsapp_transient")
      expect(deliveries.last.fallback_of_id).to eq(deliveries.to_a[2].id)
    end
  end

  # BUG-086 (owner decision D1, 2026-12-24): the job's fallbacks used to check
  # only the country list, so a merely ENABLED SMS channel (the Fake adapter in
  # development) "received" the code and the user saw a code screen although no
  # message existed. Every fallback now needs SMS to be available, as the
  # provider-callback path always did.
  describe "SMS fallback only to an available channel (BUG-086)" do
    def sms_not_live!
      allow(Messaging).to receive(:live?).and_call_original
      allow(Messaging).to receive(:live?).with("sms").and_return(false)
    end

    it "sends nothing by SMS after an immediate rejection while SMS is enabled but not live" do
      sms_not_live!
      fake.fail_next!(retryable: false, failure_kind: :recipient, error_code: "meta:131030")
      handle = issue

      expect(deliveries.pluck(:channel, :status)).to eq([ %w[whatsapp failed] ])
      expect(sent_on("sms")).to be_empty
      expect(challenge_for(handle)).to have_attributes(delivery_state: "failed", delivery_channel: "whatsapp",
                                                       code_digest: nil, fallback_at: nil)
      expect(current(handle).delivery_state).to eq("failed")
    end

    it "sends nothing by SMS after an immediate rejection while the SMS breaker is open" do
      Messaging::ChannelState.for!("sms").update!(state: "open", reason: "manual", reopen_at: 1.hour.from_now)
      fake.fail_next!(retryable: false, failure_kind: :recipient)
      handle = issue

      expect(deliveries.pluck(:channel)).to eq(%w[whatsapp])
      expect(sent_on("sms")).to be_empty
      expect(challenge_for(handle)).to have_attributes(delivery_state: "failed", fallback_at: nil)
    end

    it "does not schedule an SMS attempt when WhatsApp's transient retries run out and SMS is not live" do
      sms_not_live!
      fake.fail_next!(3, retryable: true)
      handle = issue

      expect(deliveries.pluck(:channel)).to eq(%w[whatsapp whatsapp whatsapp])
      expect(sent_on("sms")).to be_empty
      expect(challenge_for(handle)).to have_attributes(delivery_state: "failed", delivery_channel: "whatsapp",
                                                       fallback_at: nil)
    end
  end

  describe "silent per-destination caps (5 / hour, 10 / day) across both channels" do
    it "counts every WhatsApp and SMS attempt and never sends the fallback past the cap" do
      3.times do
        fake.fail_next!(retryable: false, failure_kind: :recipient)
        issue
        travel 1.minute
      end
      # 6 attempts would exceed 5 per hour: the 3rd start's SMS fallback must not go out.
      expect(Messaging::Delivery.attempted.count).to eq(5)
      expect(sent_on("sms").size).to eq(2)
      last = Verification::Challenge.order(:id).last
      expect(last).to have_attributes(delivery_state: "failed", code_digest: nil)
    end
  end

  describe "anonymous flows never disclose delivery progress" do
    it "shows a recovery handle as queued on the started channel, even after a fallback" do
      fake.fail_next!(retryable: false, failure_kind: :recipient)
      handle = issue(purpose: "password_recovery")
      shown = Verification.handle(public_id: handle.public_id, purpose: "password_recovery")
      expect(shown.delivery_state).to eq("queued")
      expect(shown.delivery_channel).to eq("whatsapp")
      expect(challenge_for(handle).delivery_channel).to eq("sms")
    end
  end
end
