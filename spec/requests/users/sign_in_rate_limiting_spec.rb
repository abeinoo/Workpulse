require "rails_helper"

# POST /users/sign_in rate limits (Users::SessionsController, OA-S9 / OTP TQ-12):
# 10 per IP + typed login per 5 minutes and 60 per IP per minute — the API
# login's limits and key. The test env uses a null cache store (no limits);
# swap in a real store, as the registration rate-limiting spec does.
RSpec.describe "Web sign-in rate limiting", type: :request do
  let(:business) { create(:business) }
  let!(:employee) { create(:user, :phone_only, business: business, phone_number: "01012345678") }
  let!(:email_user) { create(:user, business: business, email: "staff@example.com") }

  around do |example|
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rails.cache = original
  end

  def sign_in_with(login, password = "password123", ip: "10.0.0.1")
    post user_session_path, params: { user: { login: login, password: password } },
                            headers: { "REMOTE_ADDR" => ip }
  end

  def rate_limited?
    response.status == 429 &&
      response.body.include?(ERB::Util.html_escape(I18n.t("auth.sign_in.rate_limited")))
  end

  def signed_in?
    get root_path
    !response.redirect? || response.location != new_user_session_url
  end

  it "signs in normally below the limit" do
    sign_in_with("01012345678")
    expect(response).to redirect_to(root_path)
    expect(signed_in?).to be(true)
  end

  it "keeps the existing failure answer below the limit" do
    sign_in_with("01012345678", "wrong-password")
    expect(response).to have_http_status(:unprocessable_content)
    expect(signed_in?).to be(false)
  end

  it "allows 10 attempts per login per IP, then refuses even the correct password" do
    10.times { sign_in_with("01012345678", "wrong-password") }
    expect(response).to have_http_status(:unprocessable_content)

    sign_in_with("01012345678")
    expect(rate_limited?).to be(true)
    expect(signed_in?).to be(false)
  end

  it "lifts the limit after the 5-minute window" do
    11.times { sign_in_with("01012345678", "wrong-password") }
    expect(rate_limited?).to be(true)

    travel 6.minutes do
      sign_in_with("01012345678")
      expect(response).to redirect_to(root_path)
    end
  end

  it "counts equivalent phone formats as one login" do
    %w[01012345678 +201012345678 201012345678 00201012345678 ٠١٠١٢٣٤٥٦٧٨].each do |format|
      2.times { sign_in_with(format, "wrong-password") }
    end

    sign_in_with("+20 101 234 5678")
    expect(rate_limited?).to be(true)
  end

  it "treats email logins case-insensitively as one login" do
    5.times { sign_in_with("STAFF@example.com", "wrong-password") }
    5.times { sign_in_with("staff@example.com", "wrong-password") }

    sign_in_with("Staff@Example.com")
    expect(rate_limited?).to be(true)
  end

  it "gives the same throttled answer for an unknown login as for a real one (no enumeration)" do
    11.times { sign_in_with("01012345678", "wrong-password") }
    real_status = response.status
    real_body   = response.body

    11.times { sign_in_with("01099999999", "wrong-password") }
    expect(response.status).to eq(real_status)
    expect(response.body).to eq(real_body)
  end

  it "does not let one employee's failures block a colleague on the same IP" do
    11.times { sign_in_with("01099999999", "wrong-password") }

    sign_in_with("01012345678")
    expect(response).to redirect_to(root_path)
  end

  it "counts the same login independently per IP" do
    11.times { sign_in_with("01012345678", "wrong-password", ip: "10.0.0.1") }

    sign_in_with("01012345678", ip: "10.0.0.2")
    expect(response).to redirect_to(root_path)
  end

  it "caps attempts per IP at 60 per minute across different logins" do
    60.times { |i| sign_in_with("0109#{i.to_s.rjust(7, '0')}", "wrong-password") }
    expect(response).to have_http_status(:unprocessable_content)

    sign_in_with("staff@example.com")
    expect(rate_limited?).to be(true)
  end

  it "never puts the typed login in the cache key" do
    sign_in_with("staff@example.com", "wrong-password")
    keys = Rails.cache.instance_variable_get(:@data).keys.join(" ")
    expect(keys).not_to include("staff@example.com")
    expect(keys).not_to include("01012345678")
  end

  it "leaves the API login limits independent of the web form" do
    11.times { sign_in_with("01012345678", "wrong-password") }
    expect(rate_limited?).to be(true)

    post "/api/v1/auth/login", params: { session: { login: "01012345678", password: "password123" } },
                               headers: { "REMOTE_ADDR" => "10.0.0.1" }
    expect(response).to have_http_status(:ok)
  end
end
