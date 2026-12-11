require "rails_helper"

RSpec.describe "Verification housekeeping jobs" do
  def challenge(created_at:, status: "pending")
    travel_to(created_at) do
      Verification::Challenge.create!(public_id: SecureRandom.uuid, purpose: "password_recovery", channel: "sms",
                                      destination_digest: SecureRandom.hex, supersede_key_digest: SecureRandom.hex,
                                      destination: "+201012345678",
                                      destination_hint: "+20••78", locale: "en", last_sent_at: Time.current,
                                      status: status)
    end
  end

  it "expires open challenges past their 30-minute lifetime and drops the destination" do
    stale = challenge(created_at: 31.minutes.ago)
    fresh = challenge(created_at: 5.minutes.ago)
    Verification::ExpiryJob.perform_now
    expect(stale.reload).to have_attributes(status: "expired", destination: nil)
    expect(fresh.reload.status).to eq("pending")
  end

  it "deletes challenges older than 12 months" do
    old    = challenge(created_at: 13.months.ago, status: "consumed")
    recent = challenge(created_at: 11.months.ago, status: "consumed")
    Verification::RetentionJob.perform_now
    expect(Verification::Challenge.where(id: old.id)).to be_empty
    expect(Verification::Challenge.where(id: recent.id)).to exist
  end
end
