require "rails_helper"

# CSRF for the phone sign-in cookie: exact Origin, Fetch Metadata and the
# session's own token, all of them, before anything is read or written
# (docs/architecture/phone_otp_sign_in.md §8.5; D-3). The Rails forgery
# protection is off in this environment, which shows these checks do not rely on it.
RSpec.describe "Phone sign-in CSRF protection", type: :request do
  include ActiveJob::TestHelper

  let(:business) { create(:business, phone_country: "EG", default_locale: "en") }
  let(:role) { create(:permission_role, business: business, permissions: %w[view_shifts manage_shifts]) }
  let(:user) { phone_user!("+201012345678", status: "verified", business: business, permission_role: role) }
  let(:origin) { PhoneSignInRequestHelpers::PHONE_ORIGIN }

  before { create_phone_switch!(enabled: true) }

  def data = response.parsed_body["data"]

  # nil removes the header.
  def headers_with(csrf = nil, **changes)
    phone_browser_headers.merge({ "X-CSRF-Token" => csrf }, changes.transform_keys { |k| k.to_s.tr("_", "-") }).compact
  end

  # Every statement on the tables a refusal must not reach.
  def touched_tables
    seen = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| seen << payload[:sql] }
    yield
    seen.grep(/api_sessions|api_access_tokens|verification_challenges|audit_logs|phone_sign_in_switch|"users"/)
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  refused = {
    "missing"          => { Origin: nil }, "empty" => { Origin: "" }, "null" => { Origin: "null" },
    "two values"       => { Origin: "http://app.test, http://app.test" }, "trailing slash" => { Origin: "http://app.test/" },
    "upper case"       => { Origin: "HTTP://APP.TEST" }, "other scheme" => { Origin: "https://app.test" },
    "other port"       => { Origin: "http://app.test:8080" }, "www" => { Origin: "http://www.app.test" },
    "subdomain"        => { Origin: "http://x.app.test" }, "suffix" => { Origin: "http://app.test.evil.example" },
    "request host"     => { Origin: "http://www.example.com" }, "foreign" => { Origin: "https://evil.example" },
    "cross-site fetch" => { Sec_Fetch_Site: "cross-site" }, "same-site fetch" => { Sec_Fetch_Site: "same-site" },
    "a navigation"     => { Sec_Fetch_Mode: "navigate" }
  }

  refused.each do |name, change|
    it "refuses #{name} before reading or writing anything (T7)" do
      csrf = phone_sign_in!(user)
      token, code = request_phone_code(user.phone_number)
      requests = [
        -> { post "/api/v1/auth/phone_otp/session", params: { challenge_token: token, otp_code: code }, headers: headers_with(**change), as: :json },
        -> { delete "/api/v1/auth/phone_otp/session", headers: headers_with(csrf, **change), as: :json },
        -> { post "/api/v1/shifts", params: { shift: { name: "X" } }, headers: headers_with(csrf, **change), as: :json }
      ]
      requests.each do |request|
        expect(touched_tables(&request)).to be_empty
        expect(response).to have_http_status(:forbidden)
        expect(set_cookie_lines).to be_empty
      end
      expect(Verification::Challenge.last).to have_attributes(status: "pending", attempts_count: 0)
      expect(ApiSession.last.revoked_at).to be_nil

      post "/api/v1/auth/phone_otp/session", params: { challenge_token: token, otp_code: code }, headers: headers_with, as: :json
      expect(response).to have_http_status(:ok), "control: the same request with the trusted Origin works"
    end
  end

  it "accepts a write with the trusted Origin and this session's token only (T5, T6, T10)" do
    foreign = OrganizationAccess::ApiTokens.phone_csrf_token(OrganizationAccess::ApiTokens.generate("wpc_"))
    csrf = phone_sign_in!(user)
    write = lambda do |token|
      post "/api/v1/shifts", params: { shift: { name: "Morning", shift_type: "fixed_time", start_time: "09:00",
                                                end_time: "17:00", required_hours: 8 } }, headers: headers_with(token), as: :json
    end
    get "/api/v1/auth/csrf", as: :json
    [ nil, "", "wrong", foreign, data["csrf_token"], csrf.chop ].each do |token|
      expect { write.call(token) }.not_to change(Shift, :count)
      expect(response).to have_http_status(:forbidden)
      expect(set_cookie_lines).to be_empty
    end
    expect { write.call(csrf) }.to change(Shift, :count).by(1)
    expect(response).to have_http_status(:created)
  end

  it "lets the realm header get past neither the Origin check nor the CSRF token" do
    marker = { Api::PhoneCookieRealm::REALM_HEADER => "api_cookie" }
    csrf = phone_sign_in!(user)
    expect(touched_tables { post "/api/v1/shifts", params: { shift: { name: "X" } }, headers: headers_with(csrf, Origin: "https://evil.example").merge(marker), as: :json }).to be_empty
    expect(response).to have_http_status(:forbidden)
    post "/api/v1/shifts", params: { shift: { name: "X" } }, headers: headers_with(nil).merge(marker), as: :json
    expect(response).to have_http_status(:forbidden)
    expect(Shift.count).to eq(0)
  end

    it "has no exemption for a client without browser headers (T8, T36)" do
    csrf = phone_sign_in!(user)
    post "/api/v1/shifts", params: { shift: { name: "X" } }, headers: { "X-CSRF-Token" => csrf }, as: :json
    expect(response).to have_http_status(:forbidden)
  end

  it "judges a write by the method that was sent, not by _method" do
    phone_sign_in!(user)
    post "/api/v1/me", params: "_method=get", headers: { "CONTENT_TYPE" => "application/x-www-form-urlencoded" }
    expect(response).to have_http_status(:forbidden)
  end

  it "refuses cross-site reads and accepts ordinary ones (T9)" do
    phone_sign_in!(user)
    { { "Sec-Fetch-Site" => "cross-site" } => 403, { "Sec-Fetch-Site" => "same-site" } => 403, { "Origin" => "https://evil.example" } => 403,
      { "Sec-Fetch-Site" => "same-origin" } => 200, { "Sec-Fetch-Site" => "none" } => 200, {} => 200, { "Origin" => origin } => 200 }
      .each do |headers, status|
        get "/api/v1/me", headers: headers, as: :json
        expect(response.status).to eq(status), headers.inspect
      end
  end

  it "accepts a missing Origin, but not a wrong one, where the native apps call (T36)" do
    allow(OrganizationAccess::ApiTokens).to receive(:enabled?).and_return(true)
    token, code = request_phone_code(user.phone_number, headers: {})
    expect(response).to have_http_status(:accepted)
    paths = { "" => { phone: user.phone_number }, "/resend" => { challenge_token: token },
              "/tokens" => { challenge_token: token, otp_code: code } }
    paths.each do |path, params|
      post "/api/v1/auth/phone_otp#{path}", params: params, headers: { "Origin" => "https://evil.example" }, as: :json
      expect(response).to have_http_status(:forbidden), path
      post "/api/v1/auth/phone_otp#{path}", params: params, headers: { "Sec-Fetch-Site" => "cross-site" }, as: :json
      expect(response).to have_http_status(:forbidden), path
    end
    verify_phone_tokens(token, code)
    expect(response).to have_http_status(:created)
  end

  it "never trusts what the request says about its own host (T35)" do
    token, code = request_phone_code(user.phone_number)
    host! "evil.example"
    verify_phone_session(token, code, headers: { "Origin" => "http://evil.example", "X-Forwarded-Host" => "evil.example" })
    expect(response).to have_http_status(:forbidden)
  end

  it "needs no HTML session token to sign in (T99)" do
    token, code = request_phone_code(user.phone_number)
    expect_no_html_cookies
    verify_phone_session(token, code)
    expect(response).to have_http_status(:ok)
    expect_no_html_cookies
  end

  it "ignores CORS: allowing another site to read answers does not let it write" do
    csrf = phone_sign_in!(user)
    post "/api/v1/shifts", params: { shift: { name: "X" } }, as: :json,
                           headers: headers_with(csrf, Origin: "https://evil.example").merge("Access-Control-Request-Method" => "POST")
    expect(response).to have_http_status(:forbidden)
  end

  it "logs a refusal without the token, the cookie or the header values" do
    phone_sign_in!(user)
    lines = []
    allow(Rails.logger).to receive(:warn) { |line| lines << line }
    post "/api/v1/shifts", headers: headers_with("guess-1"), as: :json
    post "/api/v1/shifts", headers: headers_with("guess-1", Origin: "https://evil.example"), as: :json
    events = lines.map { |line| JSON.parse(line) }
    expect(events.map { |e| [ e["event"], e["user_id"] ] }).to eq([ [ "api.phone_cookie_csrf_refused", user.id ],
                                                                  [ "api.phone_cookie_origin_refused", nil ] ])
    expect(lines.join).not_to match(/guess-1|evil\.example|wpc_/)
  end
end
