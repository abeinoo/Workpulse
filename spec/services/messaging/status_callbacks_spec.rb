require "rails_helper"

RSpec.describe Messaging::StatusCallbacks do
  let(:fake)  { Messaging::Adapters::Fake }
  let(:phone) { "+201012345678" }

  before { travel_to(Time.zone.local(2026, 12, 16, 9, 0, 0)) }

  def send_message(channel: "whatsapp")
    result = Messaging.deliver(channel: channel, destination: phone, template: "verification_code", category: "notice",
                               variables: { code: "123456", minutes: 5 })
    Messaging::Delivery.find(result.delivery_id)
  end

  def ingest(payload) = described_class.ingest(adapter_name: "fake", **payload)

  def event(delivery, id: "evt-1", status: "delivered", failure_kind: nil)
    { id: id, message_id: delivery.provider_message_id, status: status, failure_kind: failure_kind }
  end

  describe "signature check before any processing" do
    it "refuses a tampered body, a wrong signature, missing headers and a stale timestamp — recording nothing" do
      delivery = send_message
      good = fake.signed_callback([ event(delivery) ])

      tampered = good.merge(raw_body: good[:raw_body].sub("delivered", "failed"))
      wrong    = good.merge(headers: good[:headers].merge("X-Fake-Signature" => "0" * 64))
      missing  = good.merge(headers: {})
      stale    = fake.signed_callback([ event(delivery) ], timestamp: 10.minutes.ago.to_i)

      [ tampered, wrong, missing, stale ].each do |payload|
        expect(ingest(payload).status).to eq(:invalid_signature)
      end
      expect(Messaging::DeliveryEvent.count).to eq(0)
    end

    it "accepts Rack-style header names" do
      delivery = send_message
      payload = fake.signed_callback([ event(delivery) ])
      rack = payload[:headers].transform_keys { |k| "HTTP_#{k.upcase.tr('-', '_')}" }
      expect(ingest(payload.merge(headers: rack))).to be_ok
    end

    it "is unsupported for an adapter without callbacks or an unknown adapter" do
      expect(described_class.ingest(adapter_name: "email", raw_body: "{}", headers: {}).status).to eq(:unsupported)
      expect(described_class.ingest(adapter_name: "nope", raw_body: "{}", headers: {}).status).to eq(:unsupported)
    end
  end

  describe "recording" do
    it "records each provider event once, append-only, with no body or destination" do
      delivery = send_message
      payload = fake.signed_callback([ event(delivery) ])

      first  = ingest(payload)
      second = ingest(payload)
      expect([ first.recorded, first.duplicates, second.recorded, second.duplicates ]).to eq([ 1, 0, 0, 1 ])

      row = Messaging::DeliveryEvent.sole
      expect(row).to have_attributes(delivery_id: delivery.id, provider: "fake", provider_event_id: "evt-1", status: "delivered")
      expect(row).to be_readonly
      expect(row.attributes.values.compact.map(&:to_s).join).not_to include(phone, "123456")
      expect(delivery.reload).to be_readonly
    end

    it "ignores events for unknown messages and malformed events" do
      delivery = send_message
      payload = fake.signed_callback([
        { id: "x", message_id: "fake-unknown", status: "delivered" },
        event(delivery, id: "y", status: "exploded"),
        event(delivery, id: "z", status: "failed", failure_kind: "cosmic")
      ])
      outcome = ingest(payload)
      expect([ outcome.recorded, outcome.unknown ]).to eq([ 0, 3 ])
      expect(Messaging::DeliveryEvent.count).to eq(0)
    end
  end

  describe "circuit breaker" do
    it "counts provider-wide failures, never recipient-specific ones, and each event only once" do
      delivery = send_message
      ingest(fake.signed_callback([ event(delivery, id: "r", status: "failed", failure_kind: "recipient") ]))
      expect(Messaging::ChannelState.for!("whatsapp").consecutive_failures).to eq(0)

      provider = fake.signed_callback([ event(delivery, id: "p", status: "failed", failure_kind: "provider") ])
      2.times { ingest(provider) }
      expect(Messaging::ChannelState.for!("whatsapp").consecutive_failures).to eq(1)
    end
  end

  describe "listeners" do
    after { described_class.unsubscribe("spec") }

    it "hands every event (duplicates flagged) to listeners and reports listener errors by class only" do
      delivery = send_message
      seen = []
      described_class.subscribe("spec", ->(update) { seen << update })
      payload = fake.signed_callback([ event(delivery) ])
      2.times { ingest(payload) }
      expect(seen.map(&:duplicate)).to eq([ false, true ])
      expect(seen.first).to have_attributes(delivery_id: delivery.id, channel: "whatsapp", status: "delivered")

      described_class.subscribe("spec", ->(_update) { raise ArgumentError, "secret #{phone}" })
      reported = []
      allow(Rails.error).to receive(:report) { |error, **| reported << error }
      outcome = ingest(fake.signed_callback([ event(delivery, id: "evt-2") ]))
      expect(outcome.listener_errors).to eq(1)
      expect(reported.map(&:message)).to all(include("ArgumentError"))
      expect(reported.map(&:message).join).not_to include(phone)
    end
  end
end
