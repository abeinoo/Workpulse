require "rails_helper"

# The D17 per-destination caps under real concurrency (two connections): two
# delivery jobs for DIFFERENT challenges (different purposes) to the SAME
# destination, with one send left under the hourly cap. The destination lock
# makes the cap check and the delivery record atomic, so exactly one is sent.
RSpec.describe "Verification delivery cap race (two connections)" do
  include_context "otp two connections"

  it "never exceeds the hourly cap across concurrent jobs" do
    phone = "+201012345678"
    4.times do
      Messaging::Delivery.create!(channel: "sms", category: "verification", template: "verification_code",
                                  destination_digest: Messaging.destination_digest(phone), provider: "fake", status: "sent")
    end
    ids = %w[account_activation contact_verification].map do |purpose|
      Verification::Challenge.create!(public_id: SecureRandom.uuid, purpose: purpose, channel: "sms",
                                      destination_digest: Messaging.destination_digest(phone),
                                      supersede_key_digest: SecureRandom.hex, destination: phone,
                                      destination_hint: "••••••78", locale: "en", last_sent_at: Time.current,
                                      code_expires_at: 5.minutes.from_now).id
    end
    original = Messaging::Adapters::Fake.method(:deliver)
    allow(Messaging::Adapters::Fake).to receive(:deliver) do |**args|
      sleep 0.3 # widen the window between the cap check and the delivery record
      original.call(**args)
    end

    race(*ids.map { |id| -> { Verification::DeliverCodeJob.perform_now(id) || true } })

    expect(Messaging::Delivery.where(status: "sent").count).to eq(5)
    expect(Verification::Challenge.where.not(code_digest: nil).count).to eq(1)
  end
end
