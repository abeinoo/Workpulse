require "rails_helper"

RSpec.describe Messaging::CircuitBreaker do
  let(:phone) { "+201012345678" }

  before do
    I18n.backend.store_translations(:en, messaging: { templates: { spec_probe: { sms: { body: "Probe" } } } })
  end

  def configure(**settings)
    base = Messaging::Config.channel("sms")
    allow(Messaging::Config).to receive(:channel).and_call_original
    allow(Messaging::Config).to receive(:channel).with("sms").and_return(base.with(**settings))
  end

  def deliver
    Messaging.deliver(channel: "sms", destination: phone, template: "spec_probe", category: "spec")
  end

  describe "daily budget" do
    before { configure(daily_budget: 3) }

    it "opens once today's attempts reach the budget, reports it, and delivers nothing more" do
      allow(Rails.error).to receive(:report)
      3.times { expect(deliver).to be_sent }

      result = deliver
      expect(result).to be_skipped
      expect(result.error_code).to eq("circuit_open")
      expect(described_class.status("sms")).to have_attributes(state: "open", reason: "daily_budget")
      expect(Messaging.available?("sms")).to be(false)
      expect(Rails.error).to have_received(:report)
        .with(an_instance_of(described_class::Opened), hash_including(handled: true))
    end

    it "closes automatically at the next UTC day" do
      4.times { deliver }
      expect(Messaging.available?("sms")).to be(false)

      travel_to(Time.current.utc.tomorrow.beginning_of_day + 1.minute) do
        expect(Messaging.available?("sms")).to be(true)
        expect(deliver).to be_sent
      end
    end

    it "can be re-enabled manually, which waives today's budget" do
      4.times { deliver }
      described_class.reset!("sms")
      expect(described_class.status("sms")).to have_attributes(state: "closed", reason: "manual")
      expect(deliver).to be_sent
    end
  end

  describe "provider failures" do
    before { configure(failure_threshold: 3, failure_cooldown_seconds: 120) }

    it "opens after consecutive failures and closes after the cooldown" do
      allow(Rails.error).to receive(:report)
      Messaging::Adapters::Fake.fail_next!(3)
      3.times { expect(deliver).to be_failed }

      expect(described_class.status("sms")).to have_attributes(state: "open", reason: "provider_failures")
      expect(deliver).to be_skipped
      expect(Rails.error).to have_received(:report).once

      travel 121.seconds do
        expect(deliver).to be_sent
        expect(described_class.status("sms")).to have_attributes(state: "closed", consecutive_failures: 0)
      end
    end

    it "resets the failure count after a success" do
      Messaging::Adapters::Fake.fail_next!(2)
      2.times { deliver }
      deliver
      expect(described_class.status("sms").consecutive_failures).to eq(0)
    end

    it "keeps channels independent" do
      Messaging::Adapters::Fake.fail_next!(3)
      3.times { deliver }
      expect(Messaging.available?("sms")).to be(false)
      expect(Messaging.available?("whatsapp")).to be(true)
    end
  end

  it "never puts message content in the report" do
    configure(daily_budget: 1)
    reports = []
    allow(Rails.error).to receive(:report) { |error, **opts| reports << [ error.message, opts.inspect ] }
    2.times { deliver }
    expect(reports.flatten.join(" ")).not_to include("Probe")
    expect(reports.flatten.join(" ")).not_to include("1012345678")
  end
end
