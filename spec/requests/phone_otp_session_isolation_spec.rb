require "rails_helper"

# T104 — the compatibility release of phone sign-in (docs/architecture/phone_otp_implementation_plan.md §4.1).
# A browser may hold a phone sign-in cookie that this release cannot read. An
# API request that relies on it must never be answered as the HTML session's user.
RSpec.describe "Phone sign-in cookie on a release without phone sign-in", type: :request do
  let(:business) { create(:business, default_locale: "en") }
  let(:html_user) { create(:user, :owner, business: business, preferred_locale: "en") }
  let(:cookie_name) { Api::PhoneCookieRealm.cookie_name }

  def set_cookies = Array(response.headers["Set-Cookie"]).flat_map { |value| value.split("\n") }
  def session_cookie_written? = set_cookies.any? { |value| value.start_with?("_work_pulse_session=") }

  def hold_phone_cookie = cookies[cookie_name] = "wpc_unknown-to-this-release"

  def expect_phone_sign_in_ended
    expect_standard_error(:unauthorized, code: "unauthenticated")
    expect(api_json.dig("error", "details", 0, "code")).to eq("auth.api_session_ended")
  end

  # A stored HTML session: sign_in alone only signs in the next request.
  def html_session!
    cookies.delete(cookie_name)
    sign_in html_user
    get "/api/v1/me", as: :json
    expect(api_data.dig("user", "id")).to eq(html_user.id)
    expect(session_cookie_written?).to be(true)
  end

  it "control: without the realm the same request acts as the HTML user (the defect being prevented)" do
    html_session!
    hold_phone_cookie
    allow(Api::PhoneCookieRealm).to receive(:cookie_name).and_return("not-the-phone-cookie")

    get "/api/v1/me", as: :json

    expect(api_data.dig("user", "id")).to eq(html_user.id)
    expect(session_cookie_written?).to be(true)
  end

  it "answers 401, clears the cookie, writes no session cookie, and leaves the HTML session usable" do
    html_session!
    hold_phone_cookie

    get "/api/v1/me", as: :json

    expect_phone_sign_in_ended
    expect(session_cookie_written?).to be(false)
    cleared = set_cookies.grep(/\A#{Regexp.escape(cookie_name)}=;/)
    expect(cleared.size).to eq(1)
    expect(cleared.first).to match(/path=\//i).and match(/expires=Thu, 01 Jan 1970/i)
    expect(response.headers["Cache-Control"]).to include("no-store")

    get "/api/v1/me", as: :json # the browser dropped the cookie
    expect(api_data.dig("user", "id")).to eq(html_user.id)
  end

  it "answers 401 on a legacy-contract endpoint too, in the standard envelope" do
    html_session!
    hold_phone_cookie
    get "/api/v1/attendance/today", as: :json
    expect_phone_sign_in_ended
  end

  it "refuses a write before anything changes" do
    html_session!
    hold_phone_cookie
    expect do
      post "/api/v1/shifts", params: { shift: { name: "Morning", shift_type: "fixed_time", start_time: "09:00",
                                                end_time: "17:00", required_hours: 8 } }, as: :json
    end.not_to change(Shift, :count)
    expect_phone_sign_in_ended
  end

  it "refuses every API route that is not public, and never writes the session cookie" do
    html_session!
    stray = api_actions.filter_map do |verb, path, controller, action|
      next if Api::PhoneCookieRealm::PUBLIC_ACTIONS[controller.delete_prefix("api/v1/")]&.include?(action)

      hold_phone_cookie
      public_send(verb, path, as: :json)
      code = response.parsed_body.dig("error", "details", 0, "code") if response.media_type == "application/json"
      next if response.status == 401 && code == "auth.api_session_ended" && !session_cookie_written?

      "#{verb.upcase} #{path} (#{controller}##{action}): #{response.status} #{code}"
    end
    expect(stray).to be_empty, stray.join("\n")
  end

  # [verb, path, controller, action] of every staff-realm API route.
  def api_actions
    Rails.application.routes.routes.filter_map do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      next unless controller&.start_with?("api/") && action && route.verb.present?
      next unless "#{controller.camelize}Controller".constantize < Api::V1::BaseController

      path = route.path.spec.to_s.delete_suffix("(.:format)").gsub(/:\w+/, "1")
      [ route.verb.split("|").first.downcase, path, controller, action ]
    end
  end

  describe "public actions ignore the cookie" do
    it "keeps GET /auth/csrf working and does not clear the cookie" do
      hold_phone_cookie
      get "/api/v1/auth/csrf", as: :json
      expect_standard_success
      expect(set_cookies.grep(/\A#{Regexp.escape(cookie_name)}=/)).to be_empty
    end

    it "keeps the cookie logout ending the HTML session only" do
      html_session!
      hold_phone_cookie
      delete "/api/v1/auth/logout", as: :json
      expect(response).to have_http_status(:ok)
      expect(set_cookies.grep(/\A#{Regexp.escape(cookie_name)}=/)).to be_empty

      cookies.delete(cookie_name)
      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:unauthorized)
      expect(api_json.dig("error", "details")).to eq([])
    end

    it "treats a Google nonce as public for sign-in only" do
      hold_phone_cookie
      post "/api/v1/auth/google/nonce", params: { purpose: "sign_in" }, as: :json
      expect(api_json.dig("error", "details", 0, "code")).not_to eq("auth.api_session_ended")

      html_session!
      hold_phone_cookie
      post "/api/v1/auth/google/nonce", params: { purpose: "link" }, as: :json
      expect_phone_sign_in_ended
    end
  end

  it "ignores the cookie on a Bearer request" do
    password = "secret-pass-1"
    user = create(:user, business: business, password: password, password_confirmation: password)
    post "/api/v1/auth/tokens", params: { login: user.email, password: password,
                                          device: { platform: "ios", install_id: SecureRandom.uuid } }, as: :json
    token = api_data.fetch("access_token")
    html_session!
    hold_phone_cookie

    get "/api/v1/me", headers: { "Authorization" => "Bearer #{token}" }, as: :json
    expect(api_data.dig("user", "id")).to eq(user.id)

    get "/api/v1/me", headers: { "Authorization" => "Bearer wpa_invalid" }, as: :json
    expect(response).to have_http_status(:unauthorized)
    expect(response.headers["WWW-Authenticate"]).to include("invalid_token")
  end

  it "is never read by an HTML page" do
    hold_phone_cookie
    get "/"
    expect(response).to redirect_to(new_user_session_path)

    html_session!
    hold_phone_cookie
    get "/"
    expect(response).to have_http_status(:ok)
    expect(set_cookies.grep(/\A#{Regexp.escape(cookie_name)}=/)).to be_empty
  end

  it "logs the request without the HTML user" do
    html_session!
    hold_phone_cookie
    payload = nil
    subscriber = ActiveSupport::Notifications.subscribe("process_action.action_controller") { |*, data| payload = data }
    get "/api/v1/me", as: :json
    expect(payload).to include(user_id: nil, business_id: nil, auth_realm: "api_cookie")
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  describe "a request that names the phone realm (#{Api::PhoneCookieRealm::REALM_HEADER})" do
    let(:marker) { { Api::PhoneCookieRealm::REALM_HEADER => "api_cookie" } }

    # A real sign-in with "remember me", then the browser restarts: the session
    # cookie and the phone cookie (both end with the browser) are gone, the
    # remember cookie is not.
    def restarted_browser!
      html_user.update!(password: "secret-pass-1", password_confirmation: "secret-pass-1")
      post "/users/sign_in", params: { user: { login: html_user.email, password: "secret-pass-1", remember_me: "1" } }
      expect(cookies["remember_user_token"]).to be_present
      cookies.delete("_work_pulse_session")
      cookies.delete(cookie_name)
    end

    it "answers 401 without the cookie after a browser restart, never as the HTML user" do
      Rails.application.reload_routes_unless_loaded
      restarted_browser!
      get "/api/v1/me", headers: marker, as: :json

      expect_phone_sign_in_ended
      expect(response.body).not_to include(html_user.email)
      expect(session_cookie_written?).to be(false)
      expect(set_cookies.grep(/\Aremember_user_token=/)).to be_empty
    end

    it "control: the same request without the header acts as the HTML user (the defect being prevented)" do
      Rails.application.reload_routes_unless_loaded
      restarted_browser!
      get "/api/v1/me", as: :json
      expect(api_data.dig("user", "id")).to eq(html_user.id)
    end

    it "is refused with any value, with a cookie, and with a Bearer token" do
      html_session!
      [ { headers: { Api::PhoneCookieRealm::REALM_HEADER => "other" } }, { headers: marker, cookie: true },
        { headers: marker.merge("Authorization" => "Bearer wpa_whatever") } ].each do |request|
        hold_phone_cookie if request[:cookie]
        get "/api/v1/me", headers: request[:headers], as: :json
        expect_phone_sign_in_ended
        cookies.delete(cookie_name)
      end
    end

    it "keeps public actions and HTML pages unchanged" do
      get "/api/v1/auth/csrf", headers: marker, as: :json
      expect_standard_success
      html_session!
      get "/", headers: marker
      expect(response).to have_http_status(:ok)
    end
  end

  it "recognises only its own environment's cookie name" do
    expect(Api::PhoneCookieRealm.cookie_name(env: "production".inquiry)).to eq("__Host-wp_phone_session")
    expect(Api::PhoneCookieRealm.cookie_name(env: "development".inquiry)).to eq("wp_phone_session")
  end
end
