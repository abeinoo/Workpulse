require "rails_helper"

RSpec.describe "API OTP account activation", type: :request do
  include ActiveJob::TestHelper

  let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :account_activation) }
  let!(:pending) { create(:user, :unregistered, business: business, phone_number: "01012345678", email: nil) }

  def json = JSON.parse(response.body)

  def start(identifier)
    perform_enqueued_jobs { post "/api/v1/auth/activation", params: { identifier: identifier, channel: "sms" }, as: :json }
  end

  it "activates, signs in with the session cookie and never returns a code" do
    start("+201012345678")
    expect(response).to have_http_status(:accepted)
    token = json.dig("data", "challenge_token")
    code = otp_code_sent_to("+201012345678")
    expect(response.body).not_to include(code)

    post "/api/v1/auth/activation/verify", params: { challenge_token: token, otp_code: code }, as: :json
    expect(response).to have_http_status(:ok)
    activation_token = json.dig("data", "activation_token")

    post "/api/v1/auth/activation/complete",
         params: { activation_token: activation_token, password: "secret-pass-1", password_confirmation: "secret-pass-1" }, as: :json
    expect(response).to have_http_status(:ok)
    expect(json["data"]).to eq("signed_in" => true, "user_id" => pending.id)

    delete "/api/v1/auth/logout"
    expect(response).to have_http_status(:ok)
  end

  it "answers unknown identifiers with the same status and shape" do
    start("+201012345678")
    real = [ response.status, json["data"].keys.sort ]
    start("+201099999999")
    expect([ response.status, json["data"].keys.sort ]).to eq(real)
  end

  it "reports password rule failures as validation_failed" do
    start("+201012345678")
    post "/api/v1/auth/activation/verify",
         params: { challenge_token: json.dig("data", "challenge_token"), otp_code: otp_code_sent_to("+201012345678") }, as: :json
    post "/api/v1/auth/activation/complete",
         params: { activation_token: json.dig("data", "activation_token"), password: "x", password_confirmation: "x" }, as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(json.dig("error", "code")).to eq("validation_failed")
  end

  it "gives an older challenge token the same answers for real and unknown identifiers (audit H1)" do
    outcomes = %w[+201012345678 +201099999999].map do |identifier|
      start(identifier)
      older = json.dig("data", "challenge_token")
      start(identifier)
      travel(2.minutes) do
        post "/api/v1/auth/activation/resend", params: { challenge_token: older }, as: :json
        resend = [ response.status, json.dig("error", "details", 0, "code") ]
        verifies = Array.new(5) do
          post "/api/v1/auth/activation/verify", params: { challenge_token: older, otp_code: "123456" }, as: :json
          [ response.status, json.dig("error", "details", 0, "code") ]
        end
        [ resend, verifies ]
      end
    end
    expect(outcomes.first).to eq([ [ 422, "otp.not_found" ], [ [ 422, "otp.invalid" ] ] * 5 ])
    expect(outcomes.last).to eq(outcomes.first)
  end

  # Owner decision 2026-12-21: an expired code is answered like a wrong one.
  # The real account's WhatsApp delivery fails late and a NEW SMS code (5
  # minutes from the fallback) replaces it, while the unknown identifier's
  # decoy keeps its 10-minute window: without the rule, minute 7 would answer
  # otp.expired for the real account only.
  it "answers an expired code exactly like a wrong one for real and unknown identifiers, counted until locked" do
    start_at = Time.zone.local(2026, 12, 21, 9, 0, 0)
    travel_to(start_at)
    tokens = %w[+201012345678 +201099999999].index_with do |identifier|
      perform_enqueued_jobs { post "/api/v1/auth/activation", params: { identifier: identifier }, as: :json }
      json.dig("data", "challenge_token")
    end

    travel_to(start_at + 1.minute)
    whatsapp = Messaging::Delivery.where(channel: "whatsapp").sole # the decoy has none
    payload = Messaging::Adapters::Fake.signed_callback(
      [ { id: "late-failure", message_id: whatsapp.provider_message_id, status: "failed", failure_kind: "recipient" } ]
    )
    perform_enqueued_jobs { Messaging::StatusCallbacks.ingest(adapter_name: "fake", **payload) }
    sms_code = Messaging::Adapters::Fake.last_to("+201012345678")
    expect(sms_code.channel).to eq("sms")

    travel_to(start_at + 7.minutes) # real SMS code expired (minute 6); the decoy's window runs to minute 10
    outcomes = tokens.map do |_identifier, token|
      Array.new(Verification::Policy::MAX_ATTEMPTS) do
        post "/api/v1/auth/activation/verify", params: { challenge_token: token, otp_code: sms_code.variables[:code] }, as: :json
        [ response.status, json["success"], json["error"] ]
      end
    end

    expect(outcomes.first.map { |status, _, error| [ status, error.dig("details", 0, "code") ] })
      .to eq([ [ 422, "otp.invalid" ] ] * 4 + [ [ 422, "otp.locked" ] ])
    expect(outcomes.last).to eq(outcomes.first)
    expect(Verification::Challenge.where(purpose: "account_activation").pluck(:status, :attempts_count))
      .to contain_exactly([ "locked", 5 ], [ "locked", 5 ])
  end

  it "refuses a challenge token issued for another purpose" do
    other = OrganizationAccess::Identity::ChallengeToken.generate(SecureRandom.uuid, purpose: "contact_verification")
    post "/api/v1/auth/activation/verify", params: { challenge_token: other, otp_code: "123456" }, as: :json
    expect(json.dig("error", "details", 0, "code")).to eq("otp.not_found")
  end
end
