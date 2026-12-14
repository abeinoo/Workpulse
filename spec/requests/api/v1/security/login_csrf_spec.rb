require "rails_helper"

# POST /api/v1/auth/login and CSRF (Api::V1::SessionsController#verify_browser_login).
#
# A login sent by a browser (Origin / Sec-Fetch-Site / Sec-Fetch-Mode present)
# needs the CSRF token of that browser's own session, or it is refused with 403
# before any credential is read. Native clients (no browser headers), the web
# sign-in (Devise, /users/sign_in) and /api/v1/auth/tokens are unchanged.
#
# Forgery protection is switched on for these examples (off in the test
# environment by default, on in Production).
RSpec.describe "API v1 — browser login CSRF", type: :request do
  let(:business) { create(:business) }
  let!(:user) do
    create(:user, business: business, email: "staff@example.com",
                  password: "secret-pass-1", password_confirmation: "secret-pass-1")
  end

  # What a browser on another site sends with a forged form POST.
  let(:cross_site) { { "Origin" => "https://evil.example", "Sec-Fetch-Site" => "cross-site", "Sec-Fetch-Mode" => "navigate" } }
  # What the same-origin web page itself sends.
  let(:same_origin) { { "Origin" => "http://www.example.com", "Sec-Fetch-Site" => "same-origin", "Sec-Fetch-Mode" => "cors" } }

  around do |example|
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    example.run
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  # The masked token a page of this (signed-out) browser session carries.
  def page_csrf_token(session = self)
    session.get "/users/sign_in"
    session.response.body[/<meta name="csrf-token" content="([^"]+)"/, 1].tap do |token|
      raise "no csrf meta tag" if token.nil?
    end
  end

  def api_login(headers: {}, password: "secret-pass-1", login: "staff@example.com", ip: "10.0.0.1")
    post "/api/v1/auth/login", params: { login: login, password: password }, as: :json,
                               headers: headers.merge("REMOTE_ADDR" => ip)
  end

  def signed_in?
    get "/api/v1/attendance/today", as: :json
    response.status != 401
  end

  def expect_refused
    expect(response).to have_http_status(:forbidden)
    expect(response.parsed_body).to include("success" => false, "message" => I18n.t("api.errors.csrf_refused"))
    expect(signed_in?).to be(false)
  end

  describe "a browser login without a valid token for its session" do
    it "is refused when the token is missing" do
      api_login(headers: cross_site)
      expect_refused
    end

    it "is refused with an invalid token" do
      page_csrf_token
      api_login(headers: cross_site.merge("X-CSRF-Token" => "forged-token"))
      expect_refused
    end

    it "is refused with an invalid authenticity_token parameter" do
      page_csrf_token
      post "/api/v1/auth/login", params: { login: "staff@example.com", password: "secret-pass-1",
                                           authenticity_token: "forged-token" },
                                 headers: cross_site
      expect_refused
    end

    it "is refused with a token issued to another browser session" do
      other_token = page_csrf_token(open_session)
      page_csrf_token # this browser has a session of its own, with a different token

      api_login(headers: cross_site.merge("X-CSRF-Token" => other_token))
      expect_refused
    end

    it "is refused with a token whose session has expired (cookie gone)" do
      token = page_csrf_token
      cookies.to_hash.each_key { |name| cookies.delete(name) }

      api_login(headers: cross_site.merge("X-CSRF-Token" => token))
      expect_refused
    end

    it "is refused even from the app's own origin (headers are not trusted as proof)" do
      api_login(headers: same_origin)
      expect_refused
    end

    {
      "Origin only"               => { "Origin" => "https://evil.example" },
      "Origin: null (sandboxed)"  => { "Origin" => "null" },
      "Sec-Fetch-Site only"       => { "Sec-Fetch-Site" => "cross-site" },
      "Sec-Fetch-Mode only"       => { "Sec-Fetch-Mode" => "navigate" },
      "Sec-Fetch-Site: none"      => { "Sec-Fetch-Site" => "none" },
      "lower-case header names"   => { "origin" => "https://evil.example", "sec-fetch-site" => "cross-site" }
    }.each do |label, headers|
      it "is refused for any browser header combination (#{label})" do
        api_login(headers: headers)
        expect_refused
      end
    end

    it "is refused for a form-encoded POST (what a cross-site HTML form sends)" do
      post "/api/v1/auth/login", params: { session: { login: "staff@example.com", password: "secret-pass-1" } },
                                 headers: cross_site
      expect_refused
    end

    it "is decided before any credential is read" do
      expect(User).not_to receive(:find_by)
      expect(User).not_to receive(:find_by_phone_login)
      expect_any_instance_of(User).not_to receive(:valid_password?)

      api_login(headers: cross_site)
      expect(response).to have_http_status(:forbidden)
    end

    it "answers a wrong password and a right one identically (no credential oracle)" do
      api_login(headers: cross_site, password: "wrong")
      wrong = [ response.status, response.body ]
      api_login(headers: cross_site)

      expect([ response.status, response.body ]).to eq(wrong)
    end

    it "logs the refusal without the login, password, token or session cookie" do
      io  = StringIO.new
      tap = ActiveSupport::Logger.new(io)
      Rails.logger.broadcast_to(tap)
      begin
        token = page_csrf_token
        api_login(headers: cross_site.merge("X-CSRF-Token" => "#{token}x"), password: "Very-Secret-Pw-42")
      ensure
        Rails.logger.stop_broadcasting_to(tap)
      end

      log = io.string
      expect(log).to include("api.login_csrf_refused")
      session_cookie = cookies.to_hash.values.compact.map(&:to_s).reject(&:empty?)
      [ "Very-Secret-Pw-42", "staff@example.com", token, *session_cookie ].each do |secret|
        expect(log).not_to include(secret)
      end
    end
  end

  describe "rate limiting" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original
    end

    it "counts refused browser attempts against the per-login limit" do
      10.times { api_login(headers: cross_site) }
      expect(response).to have_http_status(:forbidden)

      api_login # native, correct password
      expect(response).to have_http_status(:too_many_requests)
    end

    it "answers 429 rather than 403 once the limit is reached" do
      11.times { api_login(headers: cross_site) }
      expect(response).to have_http_status(:too_many_requests)
    end
  end

  describe "a browser login with its own session's valid token" do
    it "signs in (X-CSRF-Token header)" do
      token = page_csrf_token
      api_login(headers: same_origin.merge("X-CSRF-Token" => token))

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("data", "id")).to eq(user.id)
      expect(signed_in?).to be(true)
    end

    it "signs in (authenticity_token parameter)" do
      token = page_csrf_token
      post "/api/v1/auth/login", params: { authenticity_token: token,
                                           session: { login: "staff@example.com", password: "secret-pass-1" } },
                                 headers: same_origin.except("Origin")
      expect(response).to have_http_status(:ok)
    end

    it "still gets the uniform 401 for wrong credentials" do
      token = page_csrf_token
      api_login(headers: same_origin.merge("X-CSRF-Token" => token), password: "wrong")

      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body).to include("success" => false, "message" => "Invalid credentials")
    end
  end

  describe "unchanged paths" do
    it "a native login (no browser headers) needs no token" do
      api_login
      expect(response).to have_http_status(:ok)
      expect(signed_in?).to be(true)
    end

    it "a native login with wrong credentials keeps the uniform 401" do
      api_login(password: "wrong")
      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body).to include("success" => false, "message" => "Invalid credentials")
    end

    it "the web sign-in (Devise) accepts its own form token as before" do
      token = page_csrf_token
      post "/users/sign_in", params: { authenticity_token: token, user: { login: "staff@example.com",
                                                                          password: "secret-pass-1" } },
                             headers: same_origin
      expect(response).to have_http_status(:redirect)
      expect(signed_in?).to be(true)
    end

    it "/api/v1/auth/tokens is not affected by browser headers (it sets no cookie)" do
      post "/api/v1/auth/tokens", params: { login: "staff@example.com", password: "secret-pass-1",
                                            device: { name: "Test", platform: "ios", app_version: "1.0",
                                                      install_id: SecureRandom.uuid } },
                                  headers: cross_site, as: :json
      expect(response).to have_http_status(:created)
    end
  end
end
