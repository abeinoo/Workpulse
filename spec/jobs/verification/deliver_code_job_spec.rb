require "rails_helper"

RSpec.describe Verification::DeliverCodeJob do
  include ActiveJob::TestHelper

  let(:phone) { "+201012345678" }

  before { travel_to(Time.zone.local(2026, 12, 10, 9, 0, 0)) }

  def issue(destination: phone)
    Verification.issue(purpose: "password_recovery", channel: "sms", destination: destination, locale: "en",
                       subject: create(:user)).record
  end

  it "is enqueued with the challenge id only" do
    issue
    job = enqueued_jobs.find { |j| j[:job] == described_class }
    expect(job[:args]).to eq([ Verification::Challenge.last.id ])
    expect(job[:queue]).to eq("otp")
  end

  it "is enqueued for a decoy too (same write path, audit L4) but never delivers" do
    Verification.issue(purpose: "password_recovery", channel: "sms", destination: phone, locale: "en", decoy: true)
    expect(enqueued_jobs.select { |j| j[:job] == described_class }.size).to eq(1)
    perform_enqueued_jobs
    expect(Messaging::Adapters::Fake.inbox).to be_empty
    expect(Messaging::Delivery.count).to eq(0)
  end

  it "generates the code at delivery time and stores only its digest" do
    issue
    expect(Verification::Challenge.last.code_digest).to be_nil
    perform_enqueued_jobs
    code = otp_code_sent_to(phone)
    challenge = Verification::Challenge.last
    expect(challenge.code_digest).to be_present
    expect(Verification::Codes.matches?(challenge, code)).to be(true)
    expect(challenge.code_issued_at).to eq(Time.current)
    expect(challenge.code_expires_at).to eq(Time.current + 5.minutes)
  end

  it "does not deliver twice for the same code (idempotent re-run)" do
    issue
    id = Verification::Challenge.last.id
    perform_enqueued_jobs
    described_class.perform_now(id)
    expect(Messaging::Adapters::Fake.inbox.size).to eq(1)
  end

  it "uses the challenge's locale" do
    Verification.issue(purpose: "password_recovery", channel: "sms", destination: phone, locale: "ar", subject: create(:user))
    perform_enqueued_jobs
    expect(Messaging::Adapters::Fake.last_to(phone).body).to include("نبض العمل")
  end

  describe "silent per-destination caps (5 per hour, 10 per day)" do
    it "sends nothing past 5 per hour, without changing the answer" do
      5.times do |i|
        travel(1.minute) if i.positive?
        handle = issue
        perform_enqueued_jobs
        expect(handle).to be_present
      end
      expect(otp_codes_sent_to(phone).size).to eq(5)

      travel 1.minute
      handle = issue
      expect(handle.destination_hint).to be_present
      perform_enqueued_jobs
      expect(otp_codes_sent_to(phone).size).to eq(5)
      expect(Verification::Challenge.find_by(public_id: handle.public_id).code_digest).to be_nil
    end

    it "sends nothing past 10 per day" do
      10.times do |i|
        travel(13.minutes) if i.positive?
        issue
        perform_enqueued_jobs
      end
      expect(otp_codes_sent_to(phone).size).to eq(10)
      travel 13.minutes
      issue
      perform_enqueued_jobs
      expect(otp_codes_sent_to(phone).size).to eq(10)
    end

    it "counts each destination separately" do
      5.times { |i| travel(1.minute) if i.positive?; issue; perform_enqueued_jobs }
      issue(destination: "+201099999999")
      perform_enqueued_jobs
      expect(otp_codes_sent_to("+201099999999").size).to eq(1)
    end
  end

  describe "provider failures" do
    it "clears the digest on a transient failure and retries with a new code" do
      Messaging::Adapters::Fake.fail_next!(1, retryable: true)
      handle = issue
      perform_enqueued_jobs(only: described_class) { nil } # nothing yet
      described_class.perform_now(Verification::Challenge.last.id)
      expect(Verification::Challenge.last.code_digest).to be_nil
      retry_job = enqueued_jobs.find { |j| j[:job] == described_class && j[:args].last == 2 }
      expect(retry_job).to be_present

      perform_enqueued_jobs
      code = otp_code_sent_to(phone)
      expect(code).to be_present
      expect(Verification.verify(public_id: handle.public_id, purpose: "password_recovery", otp_code: code)).to be_ok
    end

    it "stops retrying after the last retry" do
      Messaging::Adapters::Fake.fail_next!(5, retryable: true)
      perform_enqueued_jobs { issue } # block form also runs the retries the job enqueues
      expect(Messaging::Delivery.where(status: "failed").count).to eq(3)
      expect(Verification::Challenge.last.code_digest).to be_nil
    end

    it "delivers nothing while the channel's breaker is open" do
      allow(Messaging::CircuitBreaker).to receive(:allow?).and_return(true, false)
      issue
      perform_enqueued_jobs
      expect(Messaging::Adapters::Fake.inbox).to be_empty
      expect(Verification::Challenge.last.code_digest).to be_nil
    end
  end
end
