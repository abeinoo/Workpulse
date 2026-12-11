require "rails_helper"

RSpec.describe "API OTP contact change", type: :request do
  include ActiveJob::TestHelper

  let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :contact_change) }
  let(:user) do
    create(:user, business: business, phone_number: "01012345678", email: nil,
                  password: "secret-pass-1", password_confirmation: "secret-pass-1")
  end

  def json = JSON.parse(response.body)

  before { sign_in user }

  it "changes the contact through the challenge token" do
    perform_enqueued_jobs do
      post "/api/v1/me/contact_changes",
           params: { kind: "phone_number", new_value: "+201099999999", current_password: "secret-pass-1", channel: "sms" }, as: :json
    end
    expect(response).to have_http_status(:accepted)
    post "/api/v1/me/contact_changes/confirm",
         params: { challenge_token: json.dig("data", "challenge_token"), otp_code: otp_code_sent_to("+201099999999") }, as: :json
    expect(response).to have_http_status(:ok)
    expect(json["data"]).to eq("kind" => "phone_number", "status" => "verified")
  end

  it "refuses generically" do
    post "/api/v1/me/contact_changes",
         params: { kind: "phone_number", new_value: "+201099999999", current_password: "wrong", channel: "sms" }, as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(json.dig("error", "details", 0, "code")).to eq("otp.change_refused")
  end
end
