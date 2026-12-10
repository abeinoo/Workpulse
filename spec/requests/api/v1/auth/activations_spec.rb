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

  it "refuses a challenge token issued for another purpose" do
    other = OrganizationAccess::Identity::ChallengeToken.generate(SecureRandom.uuid, purpose: "contact_verification")
    post "/api/v1/auth/activation/verify", params: { challenge_token: other, otp_code: "123456" }, as: :json
    expect(json.dig("error", "details", 0, "code")).to eq("otp.not_found")
  end
end
