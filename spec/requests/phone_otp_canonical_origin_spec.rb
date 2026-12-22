require "rails_helper"

# The production trusted origin, https://3asb.com (owner decision 2026-12-22,
# docs/architecture/phone_otp_sign_in.md §2.13), through the real realm checks:
# exactly that origin passes; the backend host, www, plain HTTP, other ports and
# look-alikes are refused before anything is read; where the cookie is created
# the Origin is required.
RSpec.describe "Phone sign-in with the production web origin", type: :request do
  include ActiveJob::TestHelper

  let(:business) { create(:business, phone_country: "EG", default_locale: "en") }
  let(:user) { phone_user!("+201012345678", status: "verified", business: business) }
  let(:production_origin) { OrganizationAccess::Identity::PhoneSignInOrigin.trusted(env: "production") }

  before do
    create_phone_switch!(enabled: true)
    allow(OrganizationAccess::Identity::PhoneSignInOrigin).to receive(:trusted).and_return(production_origin)
  end

  def browser(origin) = phone_browser_headers("Origin" => origin).compact

  it "uses https://3asb.com" do
    expect(production_origin).to eq("https://3asb.com")
  end

  it "accepts https://3asb.com for the whole cookie flow: start, sign-in, a write with the session's token" do
    token, code = request_phone_code(user.phone_number, headers: browser("https://3asb.com"))
    expect(response).to have_http_status(:accepted)
    verify_phone_session(token, code, headers: browser("https://3asb.com"))
    expect(response).to have_http_status(:ok)
    csrf = response.parsed_body.dig("data", "csrf_token")
    delete "/api/v1/auth/phone_otp/session", headers: phone_write_headers(csrf, "Origin" => "https://3asb.com")
    expect(response).to have_http_status(:ok)
  end

  refused = {
    "the backend host (APP_HOST)" => "https://workpulse.info", "backend www" => "https://www.workpulse.info",
    "www (not approved)" => "https://www.3asb.com", "plain HTTP" => "http://3asb.com", "explicit port" => "https://3asb.com:443",
    "other port" => "https://3asb.com:8443", "trailing slash" => "https://3asb.com/", "upper case" => "https://3ASB.COM",
    "suffix" => "https://3asb.com.evil.example", "prefix" => "https://evil3asb.com", "subdomain" => "https://api.3asb.com",
    "hyphenated look-alike" => "https://3asb-com.example", "two values" => "https://3asb.com, https://3asb.com",
    "null" => "null", "empty" => ""
  }

  refused.each do |label, origin|
    it "refuses #{label} before reading or writing anything" do
      post "/api/v1/auth/phone_otp", params: { phone: user.phone_number }, headers: browser(origin), as: :json
      expect(response).to have_http_status(:forbidden)
      expect(enqueued_jobs).to be_empty
      expect(Verification::Challenge.count).to eq(0)
    end
  end

  it "requires the Origin where the cookie is created, and refuses the backend host there too" do
    token, code = request_phone_code(user.phone_number, headers: browser("https://3asb.com"))
    verify_phone_session(token, code, headers: browser(nil))
    expect(response).to have_http_status(:forbidden)
    verify_phone_session(token, code, headers: browser("https://workpulse.info"))
    expect(response).to have_http_status(:forbidden)
    expect(ApiSession.count).to eq(0)
  end
end
