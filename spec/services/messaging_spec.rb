require "rails_helper"

RSpec.describe Messaging do
  let(:phone) { "+201012345678" }

  before do
    I18n.backend.store_translations(:en, messaging: { templates: { spec_probe: {
      sms:   { body: "Probe %{secret}" },
      email: { subject: "Probe", body: "Probe body %{secret}" }
    } } })
    I18n.backend.store_translations(:ar, messaging: { templates: { spec_probe: {
      sms: { body: "اختبار %{secret}" }
    } } })
  end

  def deliver(**overrides)
    described_class.deliver(channel: "sms", destination: phone, template: "spec_probe", category: "spec",
                            variables: { secret: "481516" }, **overrides)
  end

  it "renders the template and hands it to the channel's adapter" do
    result = deliver
    expect(result).to be_sent
    message = Messaging::Adapters::Fake.last_to(phone)
    expect(message.body).to eq("Probe 481516")
    expect(message.channel).to eq("sms")
  end

  it "renders in the requested locale" do
    deliver(locale: :ar)
    expect(Messaging::Adapters::Fake.last_to(phone).body).to eq("اختبار 481516")
  end

  it "records the attempt without the body or the plain destination" do
    deliver(business_id: create(:business).id)
    delivery = Messaging::Delivery.last
    expect(delivery).to have_attributes(channel: "sms", category: "spec", template: "spec_probe", status: "sent",
                                        provider: "fake", destination_digest: described_class.destination_digest(phone))
    expect(delivery.attributes.values.map(&:to_s).join(" ")).not_to include("481516")
    expect(delivery.attributes.values.map(&:to_s).join(" ")).not_to include("1012345678")
  end

  it "keeps the delivery log append-only" do
    deliver
    expect { Messaging::Delivery.last.update!(status: "failed") }.to raise_error(ActiveRecord::ReadOnlyRecord)
  end

  it "skips a disabled channel" do
    allow(Messaging::Config).to receive(:channel).and_call_original
    allow(Messaging::Config).to receive(:channel).with("sms").and_return(
      Messaging::Config.channel("sms").with(enabled: false)
    )
    expect(deliver).to be_skipped
    expect(Messaging::Adapters::Fake.inbox).to be_empty
    expect(Messaging::Delivery.last).to have_attributes(status: "skipped", error_code: "channel_disabled")
  end

  # F1 (2026-12-21): an enabled email channel whose transport is not configured
  # (production without RESEND_API_KEY) delivers nothing and is never live.
  describe "email channel without a configured transport" do
    let(:email_channel) { Messaging::Config.channel("email").with(adapter_name: "email", enabled: true, live_flag: true) }

    before do
      allow(Messaging::Config).to receive(:channel).and_call_original
      allow(Messaging::Config).to receive(:channel).with("email").and_return(email_channel)
      allow(Messaging::Adapters::Email).to receive(:delivery_configured?).and_return(false)
    end

    def deliver_email
      described_class.deliver(channel: "email", destination: "a@example.com", template: "spec_probe", category: "spec",
                              variables: { secret: "481516" })
    end

    it "skips with channel_unconfigured, records it, and never reaches ActionMailer" do
      expect(Messaging::Mailer).not_to receive(:plain_message)
      result = deliver_email
      expect(result).to have_attributes(status: :skipped, error_code: "channel_unconfigured")
      expect(Messaging::Delivery.last).to have_attributes(status: "skipped", error_code: "channel_unconfigured",
                                                          provider: "email")
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    it "does not count towards the circuit breaker" do
      3.times { deliver_email }
      expect(Messaging::CircuitBreaker.allow?("email")).to be(true)
    end

    it "is neither live nor available, so no flow can offer it" do
      expect(described_class.live?("email")).to be(false)
      expect(described_class.available?("email")).to be(false)
    end

    it "delivers once the transport is configured (control)" do
      allow(Messaging::Adapters::Email).to receive(:delivery_configured?).and_return(true)
      expect(described_class.live?("email")).to be(true)
      expect(deliver_email).to be_sent
      expect(ActionMailer::Base.deliveries.size).to eq(1)
    ensure
      ActionMailer::Base.deliveries.clear
    end
  end

  it "leaves adapters without a transport check unchanged (the fake adapter still delivers)" do
    expect(Messaging::Adapters::Fake).not_to respond_to(:delivery_configured?)
    expect(deliver).to be_sent
  end

  it "skips a phone destination outside the channel's country allow-list" do
    result = deliver(destination: "+14155550100")
    expect(result).to be_skipped
    expect(result.error_code).to eq("destination_not_allowed")
    expect(Messaging::Adapters::Fake.inbox).to be_empty
  end

  it "refuses non-E.164 phone destinations" do
    expect(deliver(destination: "01012345678")).to be_skipped
  end

  it "records an adapter exception by class name only, never its message" do
    allow(Messaging::Adapters::Fake).to receive(:deliver).and_raise(RuntimeError, "provider said: Probe 481516 to #{phone}")
    result = deliver
    expect(result).to be_failed
    expect(result.error_code).to eq("exception:RuntimeError")
    expect(Messaging::Delivery.last.error_code).to eq("exception:RuntimeError")
  end

  it "raises for a missing template without quoting the variables" do
    expect { deliver(template: "no_such_template") }
      .to raise_error(Messaging::Templates::Missing) { |e| expect(e.message).not_to include("481516") }
  end

  it "drops the I18n error as cause when an interpolation argument is missing" do
    error = nil
    begin
      described_class.deliver(channel: "sms", destination: phone, template: "spec_probe", category: "spec", variables: {})
    rescue Messaging::Templates::Missing => e
      error = e
    end
    expect(error).to be_present
    expect(error.cause).to be_nil
  end

  it "rejects an unknown channel and a malformed category" do
    expect { deliver(channel: "pigeon") }.to raise_error(Messaging::UnknownChannel)
    expect { deliver(category: "Bad Category!") }.to raise_error(ArgumentError)
  end

  describe ".available?" do
    it "requires a live channel, not merely an enabled one" do
      allow(Messaging::Config).to receive(:channel).and_call_original
      allow(Messaging::Config).to receive(:channel).with("sms").and_return(Messaging::Config.channel("sms").with(live_flag: false))
      expect(described_class.available?("sms")).to be(false)
      expect(described_class.available?("whatsapp")).to be(true)
    end

    it "is never true for the Fake adapter outside the test environment" do
      allow(Rails.env).to receive(:test?).and_return(false)
      expect(described_class.available?("sms")).to be(false)
    end
  end

  describe ".live?" do
    it "is true for the test channels (Fake is live-capable only in test)" do
      expect(described_class.live?("sms")).to be(true)
    end

    it "is false without the operator's live flag" do
      allow(Messaging::Config).to receive(:channel).and_call_original
      allow(Messaging::Config).to receive(:channel).with("sms").and_return(Messaging::Config.channel("sms").with(live_flag: false))
      expect(described_class.live?("sms")).to be(false)
    end

    it "is false for a phone channel without a country allow-list" do
      allow(Messaging::Config).to receive(:channel).and_call_original
      allow(Messaging::Config).to receive(:channel).with("sms").and_return(Messaging::Config.channel("sms").with(allowed_countries: []))
      expect(described_class.live?("sms")).to be(false)
    end

    it "is never true for the Fake adapter outside the test environment" do
      allow(Rails.env).to receive(:test?).and_return(false)
      expect(described_class.live?("sms")).to be(false)
    end
  end

  describe ".destination_digest" do
    it "is a keyed digest, stable per value and not the plain SHA-256" do
      digest = described_class.destination_digest(phone)
      expect(digest).to eq(described_class.destination_digest(phone))
      expect(digest).not_to eq(Digest::SHA256.hexdigest(phone))
      expect(digest).not_to eq(described_class.destination_digest("+201012345679"))
    end
  end
end
