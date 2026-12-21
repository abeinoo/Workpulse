require "rails_helper"

# Verification under real concurrency (two database connections): the row lock
# serializes attempts, so a code verifies at most once and a proof is consumed
# at most once, whatever the interleaving.
RSpec.describe "Verification concurrency (two connections)" do
  include_context "otp two connections"
  include ActiveJob::TestHelper

  let(:phone) { "+201012345678" }

  def issued_handle
    handle = nil
    perform_enqueued_jobs do
      handle = Verification.issue(purpose: "password_recovery", channel: "sms", destination: phone,
                                  locale: "en", business_id: nil).record
    end
    handle
  end

  it "lets the same correct code verify only once" do
    handle = issued_handle
    code = otp_code_sent_to(phone)
    attempt = -> { Verification.verify(public_id: handle.public_id, purpose: "password_recovery", otp_code: code) }

    results = race(attempt, attempt, attempt)
    expect(results.count(&:ok?)).to eq(1)
    expect(results.reject(&:ok?).map(&:error)).to all(eq(:invalid))
  end

  it "counts concurrent wrong attempts exactly (no lost updates)" do
    handle = issued_handle
    wrong = otp_code_sent_to(phone) == "000000" ? "111111" : "000000"
    attempt = -> { Verification.verify(public_id: handle.public_id, purpose: "password_recovery", otp_code: wrong) }

    results = race(*Array.new(5) { attempt })
    expect(results.map(&:error).tally).to eq(invalid: 4, locked: 1)
    expect(Verification::Challenge.find_by(public_id: handle.public_id)).to have_attributes(attempts_count: 5, status: "locked")
  end

  # Two WhatsApp failure callbacks (different event ids) for the same delivery,
  # racing: the challenge row lock lets exactly one schedule the SMS fallback.
  it "lets concurrent WhatsApp failure callbacks schedule a single replacement code" do
    handle = nil
    perform_enqueued_jobs do
      handle = Verification.issue(purpose: "password_recovery", destination: phone, locale: "en", business_id: nil).record
    end
    whatsapp = Messaging::Delivery.sole
    expect(whatsapp.channel).to eq("whatsapp")
    allow(Verification::DeliverCodeJob).to receive(:perform_later) # no real queue on the worker threads

    failure = lambda do |event_id|
      lambda do
        payload = Messaging::Adapters::Fake.signed_callback(
          [ { id: event_id, message_id: whatsapp.provider_message_id, status: "failed", failure_kind: "recipient" } ]
        )
        Messaging::StatusCallbacks.ingest(adapter_name: "fake", **payload)
        :ingested
      end
    end
    expect(race(failure.call("evt-a"), failure.call("evt-b"))).to eq(%i[ingested ingested])

    challenge = Verification::Challenge.find_by!(public_id: handle.public_id)
    expect(Verification::DeliverCodeJob).to have_received(:perform_later).with(challenge.id).once
    expect(challenge).to have_attributes(delivery_state: "queued", delivery_channel: "sms", code_digest: nil)

    2.times { Verification::DeliverCodeJob.perform_now(challenge.id) } # even a duplicate job sends once
    expect(Messaging::Delivery.where(channel: "sms").count).to eq(1)
    expect(Verification::Challenge.where(public_id: handle.public_id).count).to eq(1)
  end

  it "consumes a proof only once" do
    handle = issued_handle
    proof = Verification.verify(public_id: handle.public_id, purpose: "password_recovery",
                                otp_code: otp_code_sent_to(phone)).record
    consume = lambda do
      ActiveRecord::Base.transaction { Verification.consume!(proof, purpose: "password_recovery") }
      :consumed
    rescue Verification::NotConsumable
      :refused
    end

    expect(race(consume, consume).tally).to eq(consumed: 1, refused: 1)
  end
end
