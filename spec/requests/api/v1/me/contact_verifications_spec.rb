require "rails_helper"

RSpec.describe "API OTP contact verification", type: :request do
  include ActiveJob::TestHelper

  let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :contact_verification) }
  let(:user) { create(:user, business: business, phone_number: "01012345678", email: "a@example.com") }

  def json = JSON.parse(response.body)

  it "requires authentication (standard envelope)" do
    post "/api/v1/me/contact_verifications", params: { kind: "phone_number", channel: "sms" }, as: :json
    expect(response).to have_http_status(:unauthorized)
    expect(json.dig("error", "code")).to eq("unauthenticated")
  end

  it "issues, resends and confirms with a signed challenge token, never returning a code" do
    sign_in user
    perform_enqueued_jobs do
      post "/api/v1/me/contact_verifications", params: { kind: "phone_number", channel: "sms" }, as: :json
    end
    expect(response).to have_http_status(:accepted)
    data = json["data"]
    expect(data.keys).to contain_exactly("challenge_token", "channel", "delivery_channel", "delivery_state",
                                         "destination_hint", "expires_at", "resend_available_at", "resends_remaining")
    expect(data.values_at("channel", "delivery_channel", "delivery_state")).to eq(%w[sms sms queued])
    code = otp_code_sent_to("+201012345678")
    expect(response.body).not_to include(code)

    post "/api/v1/me/contact_verifications/resend", params: { challenge_token: data["challenge_token"] }, as: :json
    expect(response).to have_http_status(:too_many_requests)
    expect(json.dig("error", "details", 0, "code")).to eq("otp.cooldown")
    expect(response.headers["Retry-After"]).to be_present

    post "/api/v1/me/contact_verifications/confirm",
         params: { challenge_token: data["challenge_token"], otp_code: code }, as: :json
    expect(response).to have_http_status(:ok)
    expect(json["data"]).to eq("kind" => "phone_number", "status" => "verified")
    expect(user.reload.phone_number_status).to eq("verified")
  end

  it "rejects a forged or other-purpose challenge token" do
    sign_in user
    post "/api/v1/me/contact_verifications/confirm", params: { challenge_token: "forged", otp_code: "123456" }, as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(json.dig("error", "details", 0, "code")).to eq("otp.not_found")
  end

  it "answers 422 otp.unavailable while the flow is off" do
    other = create(:user, business: create(:business), phone_number: "+201055555555")
    sign_in other
    post "/api/v1/me/contact_verifications", params: { kind: "phone_number", channel: "sms" }, as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(json.dig("error", "details", 0, "code")).to eq("otp.unavailable")
  end

  describe "channel policy (WhatsApp default, SMS fallback)" do
    it "defaults a phone code to WhatsApp when no channel is given and reports delivery_state" do
      sign_in user
      post "/api/v1/me/contact_verifications", params: { kind: "phone_number" }, as: :json
      expect(response).to have_http_status(:accepted)
      expect(json["data"].values_at("channel", "delivery_channel", "delivery_state")).to eq(%w[whatsapp whatsapp queued])
    end

    it "allows a controlled SMS resend after both channels failed" do
      sign_in user
      Messaging::Adapters::Fake.fail_next!(2, retryable: false, failure_kind: :recipient)
      perform_enqueued_jobs { post "/api/v1/me/contact_verifications", params: { kind: "phone_number" }, as: :json }
      token = json.dig("data", "challenge_token")

      travel 61.seconds do
        perform_enqueued_jobs do
          post "/api/v1/me/contact_verifications/resend", params: { challenge_token: token, channel: "sms" }, as: :json
        end
      end
      expect(response).to have_http_status(:accepted)
      expect(json["data"].values_at("channel", "delivery_channel", "delivery_state")).to eq(%w[sms sms queued])
      expect(otp_code_sent_to("+201012345678")).to be_present
    end
  end
end
