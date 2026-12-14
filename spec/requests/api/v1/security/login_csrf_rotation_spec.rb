require "rails_helper"

# POST /api/v1/auth/login rotates the session's CSRF token on success, as the
# web sign-in does: a token issued before the login is no longer accepted after
# it, and the browser reads a fresh one. The session itself is renewed (new
# session cookie). A failed login changes neither.
#
# Forgery protection is switched on for these examples (off in the test
# environment by default, on in Production).
RSpec.describe "API v1 — CSRF token rotation at login", type: :request do
  let(:business) { create(:business) }
  let!(:user) do
    create(:user, business: business, email: "staff@example.com",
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

  # The masked token a page of the current session carries.
  def page_csrf_token
    get "/users/sign_in"
    response.body[/<meta name="csrf-token" content="([^"]+)"/, 1].tap do |token|
      raise "no csrf meta tag" if token.nil?
    end
  end

  def session_cookie = cookies["_work_pulse_session"]

  def api_login(token: nil, headers: browser, password: "secret-pass-1")
    headers = headers.merge("X-CSRF-Token" => token) if token
    post "/api/v1/auth/login", params: { login: "staff@example.com", password: password }, as: :json, headers: headers
  end

  # A cookie-authenticated browser write that needs the session's CSRF token (#242).
  def browser_logout(token)
    delete "/api/v1/auth/logout", headers: browser.merge("X-CSRF-Token" => token), as: :json
  end

  def signed_in?
    get "/api/v1/attendance/today", as: :json
    response.status != 401
  end

  describe "a successful browser login" do
    it "no longer accepts the token issued before the login" do
      stale = page_csrf_token
      api_login(token: stale)
      expect(response).to have_http_status(:ok)

      browser_logout(stale)
      expect(response).to have_http_status(:forbidden)
      expect(signed_in?).to be(true)
    end

    it "accepts a fresh token read after the login" do
      api_login(token: page_csrf_token)

      browser_logout(page_csrf_token)
      expect(response).to have_http_status(:ok)
      expect(signed_in?).to be(false)
    end

    it "renews the session cookie" do
      token  = page_csrf_token
      before = session_cookie
      api_login(token: token)

      expect(session_cookie).to be_present
      expect(session_cookie).not_to eq(before)
    end

    # A correctly signed remember-me cookie that no longer matches the user (its
    # salt is out of date): Devise's Rememberable strategy runs and fails during
    # the request, which must not stop the rotation.
    it "rotates the token even when a stale remember-me cookie is present" do
      jar = ActionDispatch::Request.new(Rails.application.env_config.deep_dup).cookie_jar
      jar.signed["remember_user_token"] = [ [ user.id ], "stale-salt", Time.current.to_f.to_s ]
      stale = page_csrf_token
      cookies["remember_user_token"] = jar["remember_user_token"]
      expect(Devise::Strategies::Rememberable).to receive(:new).at_least(:once).and_call_original

      api_login(token: stale)
      expect(response).to have_http_status(:ok)

      browser_logout(stale)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "a failed browser login" do
    it "keeps the session's token, which still works for the next attempt" do
      token = page_csrf_token
      api_login(token: token, password: "wrong")
      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body).to include("success" => false, "message" => "Invalid credentials")

      api_login(token: token)
      expect(response).to have_http_status(:ok)
    end

    it "signs nobody in" do
      api_login(token: page_csrf_token, password: "wrong")
      expect(signed_in?).to be(false)
    end
  end

  describe "unchanged paths" do
    it "a native login (no browser headers) still signs in and its cookie session works" do
      api_login(headers: {})
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("data", "id")).to eq(user.id)
      expect(signed_in?).to be(true)
    end

    it "a native login still answers wrong credentials with the uniform 401" do
      api_login(headers: {}, password: "wrong")
      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body).to include("success" => false, "message" => "Invalid credentials")
    end

    it "the web sign-in (Devise) still rotates the token and signs in" do
      stale = page_csrf_token
      post "/users/sign_in", params: { authenticity_token: stale,
                                       user: { login: "staff@example.com", password: "secret-pass-1" } }
      expect(response).to have_http_status(:redirect)
      expect(signed_in?).to be(true)

      browser_logout(stale)
      expect(response).to have_http_status(:forbidden)
    end
  end
end
