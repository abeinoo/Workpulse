require "rails_helper"

# Owner decision 2026-12-21: for account activation and password recovery an
# expired code is answered exactly like a wrong one (:invalid, counted towards
# MAX_ATTEMPTS). A real code's expiry differs from a decoy's — here the real
# WhatsApp delivery fails late and a NEW SMS code (5 minutes from the
# fallback) replaces it, while the decoy keeps its 10-minute WhatsApp window —
# so answering :expired would reveal that the account exists. (An SMS start
# for a real account only is impossible: SMS and WhatsApp share one country
# allow-list, Messaging::Config.validate!.) Other purposes keep :expired.
RSpec.describe "Verification: expired codes in anonymous flows (real/decoy parity)" do
  include ActiveJob::TestHelper

  let(:phone)   { "+201012345678" }
  let(:unknown) { "+201099999999" }

  before { travel_to(Time.zone.local(2026, 12, 21, 9, 0, 0)) }

  # Meta reports the real WhatsApp delivery as failed (the decoy has none):
  # the real challenge gets a new SMS code valid 5 minutes from now.
  def fail_real_whatsapp_late
    delivery = Messaging::Delivery.where(channel: "whatsapp").sole
    payload = Messaging::Adapters::Fake.signed_callback(
      [ { id: SecureRandom.uuid, message_id: delivery.provider_message_id, status: "failed", failure_kind: "recipient" } ]
    )
    perform_enqueued_jobs { Messaging::StatusCallbacks.ingest(adapter_name: "fake", **payload) }
  end

  def issue(purpose, destination, decoy: false)
    perform_enqueued_jobs do
      Verification.issue(purpose: purpose, destination: destination, locale: "en", decoy: decoy,
                         subject: (decoy ? nil : create(:user)))
    end.record
  end

  def verify(handle, code) = Verification.verify(public_id: handle.public_id, purpose: handle.purpose, otp_code: code)
  def challenge(handle) = Verification::Challenge.find_by!(public_id: handle.public_id)

  # What a caller can observe: the result (never a proof here) and the counter's effect.
  def observe(result) = [ result.ok?, result.error, result.retry_after, result.record ]

  %w[account_activation password_recovery].each do |purpose|
    describe purpose do
      let!(:real)  { issue(purpose, phone) }
      let!(:decoy) { issue(purpose, unknown, decoy: true) }
      let(:start)  { Time.current }
      let(:real_code) { otp_code_sent_to(phone) } # the replacement SMS code

      before do
        start
        travel(1.minute)
        fail_real_whatsapp_late
      end

      it "really differs in stored expiry (the reason for the rule)" do
        expect(Messaging::Adapters::Fake.last_to(phone).channel).to eq("sms")
        expect(challenge(real).code_expires_at).to eq(start + 6.minutes)  # SMS code: fallback + 5
        expect(challenge(decoy).code_expires_at).to eq(start + 10.minutes) # untouched WhatsApp window
      end

      it "answers a wrong code identically, counted" do
        real_answer = observe(verify(real, "999999"))
        expect(real_answer).to eq([ false, :invalid, nil, nil ])
        expect(observe(verify(decoy, "999999"))).to eq(real_answer)
        expect([ challenge(real).attempts_count, challenge(decoy).attempts_count ]).to eq([ 1, 1 ])
      end

      it "answers an expired code — even the right one — like a wrong code, counted, for real and decoy alike" do
        travel_to(start + 7.minutes) # the real SMS code has expired; the decoy's window has not

        real_answer  = observe(verify(real, real_code))
        decoy_answer = observe(verify(decoy, real_code))
        expect(real_answer).to eq([ false, :invalid, nil, nil ])
        expect(decoy_answer).to eq(real_answer)
        expect([ challenge(real).attempts_count, challenge(decoy).attempts_count ]).to eq([ 1, 1 ])
        expect([ challenge(real).status, challenge(decoy).status ]).to eq(%w[pending pending])
      end

      it "locks both on the same attempt when the expired code is tried repeatedly" do
        travel_to(start + 11.minutes) # both codes past their windows, challenges still alive

        answers = [ real, decoy ].map do |handle|
          Array.new(Verification::Policy::MAX_ATTEMPTS + 1) { observe(verify(handle, real_code)) }
        end
        expected = [ [ false, :invalid, nil, nil ] ] * (Verification::Policy::MAX_ATTEMPTS - 1) +
                   [ [ false, :locked, nil, nil ] ] * 2
        expect(answers).to eq([ expected, expected ])
        expect([ challenge(real), challenge(decoy) ].map { |c| [ c.status, c.attempts_count ] })
          .to eq([ [ "locked", Verification::Policy::MAX_ATTEMPTS ] ] * 2)
      end

      it "still answers :expired, uncounted, once the challenge lifetime is over — never usable again" do
        travel_to(start + Verification::Policy::CHALLENGE_LIFETIME + 1.second)
        expect(observe(verify(real, real_code))).to eq([ false, :expired, nil, nil ])
        expect(observe(verify(decoy, real_code))).to eq([ false, :expired, nil, nil ])
        expect([ challenge(real), challenge(decoy) ].map { |c| [ c.status, c.attempts_count ] })
          .to eq([ [ "expired", 0 ] ] * 2)
        expect(verify(real, real_code)).not_to be_ok
      end

      it "still verifies the right code inside its window" do
        travel_to(start + 5.minutes + 59.seconds)
        expect(verify(real, real_code)).to be_ok
      end
    end
  end

  %w[contact_verification contact_change].each do |purpose|
    it "keeps :expired, uncounted, for #{purpose}" do
      handle = issue(purpose, phone)
      code = otp_code_sent_to(phone)
      travel(10.minutes + 1.second) # WhatsApp code window
      expect(observe(verify(handle, code))).to eq([ false, :expired, nil, nil ])
      expect(challenge(handle).attempts_count).to eq(0)
    end
  end
end
