require "rails_helper"

RSpec.describe "API OTP self-registration", type: :request do
  include ActiveJob::TestHelper

  let(:business) { registration_business(name: "Gedo") }
  let!(:link) { registration_link_for(business) }

  def json = JSON.parse(response.body)

  it "resolves a link to the business name only" do
    post "/api/v1/registration_links/resolve", params: { registration_token: link.token }, as: :json
    expect(json["data"]).to eq("business_name" => "Gedo", "available" => true)
    post "/api/v1/registration_links/resolve", params: { registration_token: "nope" }, as: :json
    expect(response).to have_http_status(:not_found)
  end

  it "submits through code verification and answers submitted" do
    perform_enqueued_jobs do
      post "/api/v1/registration_requests",
           params: { registration_token: link.token, first_name: "Mona", last_name: "Ali", phone_number: "01012345678", channel: "sms" },
           as: :json
    end
    expect(response).to have_http_status(:accepted)
    token = json.dig("data", "challenge_token")
    expect(response.body).not_to include(otp_code_sent_to("+201012345678"))

    post "/api/v1/registration_requests/verify", params: { challenge_token: token, otp_code: otp_code_sent_to("+201012345678") }, as: :json
    expect(response).to have_http_status(:accepted)
    expect(json["data"]).to eq("status" => "submitted")
    expect(RegistrationRequest.last).to have_attributes(first_name: "Mona", business: business)
  end

  it "refuses a tampered challenge token" do
    post "/api/v1/registration_requests/verify", params: { challenge_token: "tampered", otp_code: "123456" }, as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(json.dig("error", "details", 0, "code")).to eq("otp.not_found")
  end
end
