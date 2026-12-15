require "rails_helper"

# GET /api/v1/auth/csrf — the same-origin browser client's CSRF flow end to end:
# fetch the token, log in with it (P3-8), fetch the rotated token (O-3), write.
RSpec.describe "API v1 — CSRF token endpoint", type: :request do
  let(:business) { create(:business) }
  let!(:user) do
    create(:user, :owner, business: business, email: "staff@example.com",
                          password: "secret-pass-1", password_confirmation: "secret-pass-1")
  end
  let(:browser) { { "Origin" => "http://www.example.com", "Sec-Fetch-Site" => "same-origin", "Sec-Fetch-Mode" => "cors" } }

  around do |example|
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    example.run
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  def csrf_token
    get "/api/v1/auth/csrf", headers: browser, as: :json
    expect_standard_success
    api_data["csrf_token"]
  end

  def create_shift(token)
    post "/api/v1/shifts", params: { shift: { name: "Morning", shift_type: "fixed_time", start_time: "09:00",
                                              end_time: "17:00", required_hours: 8 } },
                           headers: browser.merge("X-CSRF-Token" => token.to_s), as: :json
  end

  it "answers without a session, never cached, naming the header and parameter" do
    get "/api/v1/auth/csrf", as: :json

    expect_standard_success
    expect(api_data).to include("header" => "X-CSRF-Token", "param" => "authenticity_token")
    expect(api_data["csrf_token"]).to be_present
    expect(response.headers["Cache-Control"]).to include("no-store")
  end

  it "supports the whole same-origin flow: token → login → fresh token → write" do
    pre_login = csrf_token
    post "/api/v1/auth/login", params: { login: "staff@example.com", password: "secret-pass-1" },
                               headers: browser.merge("X-CSRF-Token" => pre_login), as: :json
    expect(response).to have_http_status(:ok)

    expect { create_shift(pre_login) }.not_to change(Shift, :count) # rotated at sign-in
    expect(response).to have_http_status(:forbidden)

    expect { create_shift(csrf_token) }.to change(Shift, :count).by(1)
  end

  it "returns a token bound to the caller's own session" do
    mine = csrf_token
    other_session = open_session
    other_session.get "/api/v1/auth/csrf", as: :json
    theirs = other_session.response.parsed_body.dig("data", "csrf_token")

    post "/api/v1/auth/login", params: { login: "staff@example.com", password: "secret-pass-1" },
                               headers: browser.merge("X-CSRF-Token" => theirs), as: :json
    expect(response).to have_http_status(:forbidden)

    post "/api/v1/auth/login", params: { login: "staff@example.com", password: "secret-pass-1" },
                               headers: browser.merge("X-CSRF-Token" => mine), as: :json
    expect(response).to have_http_status(:ok)
  end
end
