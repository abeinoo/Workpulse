require "rails_helper"

# Audit H1 (2026-12-11): a repeated issue must supersede the previous challenge
# identically for real and decoy challenges, so an older handle reveals nothing.
RSpec.describe "Verification supersede parity (real vs decoy)" do
  include ActiveJob::TestHelper

  before { travel_to(Time.zone.local(2026, 12, 10, 9, 0, 0)) }

  let(:user) { create(:user) }

  def issue(destination, decoy:, key: nil)
    perform_enqueued_jobs do
      Verification.issue(purpose: "account_activation", channel: "sms", destination: destination, locale: "en",
                         subject: decoy ? nil : user, decoy: decoy, supersede_key: key).record
    end
  end

  def older_handle_behaviour(destination, decoy:, key: nil)
    first = issue(destination, decoy: decoy, key: key)
    issue(destination, decoy: decoy, key: key)
    travel 2.minutes
    resend = Verification.resend(public_id: first.public_id, purpose: "account_activation")
    verifies = Array.new(5) do
      Verification.verify(public_id: first.public_id, purpose: "account_activation", otp_code: "123456").error
    end
    { resend: resend.ok? ? :ok : resend.error, verifies: verifies,
      status: Verification::Challenge.find_by(public_id: first.public_id).status }
  end

  it "supersedes an older real and an older decoy challenge identically" do
    real  = older_handle_behaviour("+201012345678", decoy: false)
    decoy = older_handle_behaviour("+201099999999", decoy: true)
    expect(real).to eq(resend: :not_found, verifies: [ :invalid ] * 5, status: "cancelled")
    expect(decoy).to eq(real)
  end

  it "supersedes through the caller's supersede key even when the destination differs" do
    real_first  = issue("+201012345678", decoy: false, key: "id:2010123")
    issue("+201012345678", decoy: false, key: "id:2010123")
    decoy_first = issue("+201077777777", decoy: true, key: "id:2010999")
    issue("+201088888888", decoy: true, key: "id:2010999") # same supersede key, another destination
    statuses = [ real_first, decoy_first ].map { |h| Verification::Challenge.find_by(public_id: h.public_id).status }
    expect(statuses).to eq(%w[cancelled cancelled])
  end

  it "keeps attempt counting and lockout identical on the current handle" do
    real  = issue("+201012345678", decoy: false)
    decoy = issue("+201099999999", decoy: true)
    outcome = ->(handle) { Array.new(5) { Verification.verify(public_id: handle.public_id, purpose: "account_activation", otp_code: "000001").error } }
    expect(outcome.call(decoy)).to eq(outcome.call(real).map { |e| e == :invalid || e == :locked ? e : :invalid })
    expect(outcome.call(decoy)).to eq(%i[locked locked locked locked locked])
  end

  it "allows only one pending challenge per purpose and destination or key, decoys included" do
    issue("+201099999999", decoy: true)
    issue("+201099999999", decoy: true)
    expect(Verification::Challenge.where(status: "pending").count).to eq(1)
  end
end
