require "rails_helper"

# The phone sign-in session never touches the HTML session, and an ended one
# never falls back to it (docs/architecture/phone_otp_sign_in.md §8.4, §8.13, §8.14).
#
# A = the person signed in to the HTML application, B = the person signed in by
# phone, in the same browser. Every race and refusal has a control showing that
# the test would notice the defect.
RSpec.describe "Phone sign-in session isolation", type: :request do
  include ActiveJob::TestHelper

  let(:business) { create(:business, phone_country: "EG", default_locale: "en") }
  let(:html_user) { create(:user, :owner, business: business, password: "secret-pass-1", password_confirmation: "secret-pass-1") }
  let(:phone_user) { phone_user!("+201012345678", status: "verified", business: business) }

  before { create_phone_switch!(enabled: true) }

  def data = response.parsed_body["data"]

  # A real HTML sign-in with "remember me".
  # (Routes load lazily in tests; Warden needs them before the first request.)
  def html_sign_in!(user = html_user)
    Rails.application.reload_routes_unless_loaded
    post "/users/sign_in", params: { user: { login: user.email, password: "secret-pass-1", remember_me: "1" } }
    expect(response).to redirect_to(%r{/})
    expect(cookies["remember_user_token"]).to be_present
  end

  def html_signed_in? = get("/").then { response.status == 200 }
  def html_signed_out? = get("/").then { response.redirect_url.to_s.end_with?(new_user_session_path) }
  def hold_phone_cookie(value = "wpc_unknown") = cookies[phone_cookie_name] = value
  def me = get("/api/v1/me", as: :json)

  # [verb, path, controller, action] of every staff-realm API route.
  def api_actions
    Rails.application.routes.routes.filter_map do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      next unless controller&.start_with?("api/") && action && route.verb.present?
      next unless "#{controller.camelize}Controller".constantize < Api::V1::BaseController

      [ route.verb.split("|").first.downcase, route.path.spec.to_s.delete_suffix("(.:format)").gsub(/:\w+/, "1"), controller, action ]
    end
  end

  def realm_actions
    api_actions.reject do |_, _, controller, action|
      name = controller.delete_prefix("api/v1/")
      name == "auth/phone_otps" || Api::PhoneCookieRealm::PUBLIC_ACTIONS[name]&.include?(action)
    end
  end

  # Runs `body` as the action of GET /api/v1/me, in the controller itself.
  def stub_me(&body)
    allow_any_instance_of(Api::V1::MeController).to receive(:show) { |controller| controller.instance_exec(&body) }
  end

  describe "two people in one browser" do
    it "answers the API as B and the HTML pages as A, and changes neither HTML cookie (T1, T3, T32)" do
      html_sign_in!
      before = cookies.to_hash.slice("_work_pulse_session", "remember_user_token")
      other_user = phone_user!("+201012345679", status: "verified", business: create(:business, phone_country: "EG"))
      phone_sign_in!(other_user)
      expect_no_html_cookies

      me
      expect(data.dig("user", "id")).to eq(other_user.id)
      expect(data["session"]).to include("realm" => "api_cookie")
      expect_no_html_cookies
      expect(cookies.to_hash.slice("_work_pulse_session", "remember_user_token")).to eq(before)

      get "/"
      expect(response.body).to include(CGI.escapeHTML(html_user.full_name))
      expect(response.body).not_to include(CGI.escapeHTML(other_user.full_name))
    end

    it "ends B alone with the phone logout, and A alone with the cookie logout (T18, T19, T20)" do
      html_sign_in!
      csrf = phone_sign_in!(phone_user)

      delete "/api/v1/auth/logout", as: :json
      expect(response).to have_http_status(:ok)
      me
      expect(data.dig("user", "id")).to eq(phone_user.id)
      cookies.delete("remember_user_token")
      delete "/api/v1/auth/logout", as: :json
      expect(response).to have_http_status(:unauthorized)

      cookies.delete(phone_cookie_name)
      html_sign_in!
      csrf = phone_sign_in!(phone_user)
      delete "/api/v1/auth/phone_otp/session", headers: phone_write_headers(csrf), as: :json
      expect(data).to eq("ended" => "phone_api_session")
      expect_no_html_cookies
      session = ApiSession.where(revoked_reason: "logout").sole
      expect(AuditLog.where(action: "api_session_revoked", auditable_id: session.id).sole.actor).to eq(phone_user)
      me
      expect(data.dig("user", "id")).to eq(html_user.id)
      expect(data["session"]).to include("realm" => "cookie")
    end

    it "never answers as A when B's session has ended (T30)" do
      html_sign_in!
      phone_sign_in!(phone_user)
      ApiSession.update_all(revoked_at: Time.current, revoked_reason: "admin_revoked")
      me
      expect_phone_session_ended
      me # the browser dropped the phone cookie
      expect(data.dig("user", "id")).to eq(html_user.id)
    end

    it "control: without the realm the same request answers as A" do
      html_sign_in!
      hold_phone_cookie
      allow(Api::PhoneCookieRealm).to receive(:cookie_name).and_return("not-the-phone-cookie")
      me
      expect(data.dig("user", "id")).to eq(html_user.id)
      expect(html_cookie_lines).not_to be_empty
    end

    it "gives a Google link nonce to B, and leaves A alone as today (T92)" do
      allow(OrganizationAccess::Identity::Google).to receive(:enabled?).and_return(true) if OrganizationAccess::Identity::Google.respond_to?(:enabled?)
      html_sign_in!
      hold_phone_cookie
      post "/api/v1/auth/google/nonce", params: { purpose: "link" }, headers: phone_browser_headers, as: :json
      expect_phone_session_ended
      hold_phone_cookie
      post "/api/v1/auth/google/nonce", params: { purpose: "sign_in" }, as: :json
      expect(response.parsed_body.dig("error", "details", 0, "code")).not_to eq("auth.api_session_ended")
    end
  end

  describe "HTML pages" do
    it "stay signed out for a browser that only has the phone session, on every GET route (T2, T100)" do
      phone_sign_in!(phone_user)
      signed_in = Rails.application.routes.routes.filter_map do |route|
        controller = route.defaults[:controller]
        next if route.verb != "GET" || controller.nil? || controller.start_with?("api/", "rails/", "active_storage/", "action_mailbox/", "turbo/")

        path = route.path.spec.to_s.delete_suffix("(.:format)").gsub(/[:*]\w+/, "1")
        next if path.include?("(")

        get path
        path if response.status == 200 && response.body.include?(destroy_user_session_path)
      rescue ActiveRecord::RecordNotFound, ActionController::RoutingError, ActionController::ParameterMissing
        nil
      end
      expect(signed_in).to be_empty

      get "/"
      expect(response).to redirect_to(new_user_session_path)
    end

    it "do not accept the credential under the names of the HTML cookies (T100)" do
      phone_sign_in!(phone_user)
      credential = cookies[phone_cookie_name]
      cookies.delete(phone_cookie_name)
      cookies["_work_pulse_session"] = credential
      cookies["remember_user_token"] = credential
      expect(html_signed_out?).to be(true)
    end

    it "keep their forms valid: phone sign-in does not rotate the Rails CSRF token (T11)" do
      html_sign_in!
      get "/api/v1/auth/csrf", as: :json
      token = data["csrf_token"]
      phone_sign_in!(phone_user)
      cookies.delete(phone_cookie_name)
      original = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      delete "/api/v1/auth/logout", headers: { "X-CSRF-Token" => token, "Origin" => "http://www.example.com" }, as: :json
      expect(response).to have_http_status(:ok)
    ensure
      ActionController::Base.allow_forgery_protection = original
    end
  end

  describe "a late API answer after the HTML sign-out (T86)" do
    # The session lives in the cookie, so the order in which the browser applies
    # answers IS the race: no threads are needed.
    def late_answer(phone: true)
      html_sign_in!
      phone ? phone_sign_in!(phone_user) : nil
      kept = cookies.to_hash
      yield
      late = set_cookie_lines

      kept.each { |name, value| cookies[name] = value }
      delete "/users/sign_out"
      expect(html_signed_out?).to be(true)
      late.each { |line| cookies.merge(line) }
      late
    end

    it "does not sign A in again, for reads, writes and refusals" do
      [ -> { me },
        -> { post "/api/v1/shifts", params: {}, headers: phone_browser_headers, as: :json },
        -> { ApiSession.update_all(revoked_at: Time.current, revoked_reason: "logout") && me } ].each do |request|
        late = late_answer(&request)
        expect(late.grep(/\A(_work_pulse_session|remember_user_token)=/)).to be_empty
        expect(html_signed_out?).to be(true)
      end
    end

    it "control: without the phone cookie the late answer does sign A in again (SR-26, existing)" do
      late_answer(phone: false) { me }
      expect(html_signed_in?).to be(true)
    end
  end

  describe "the Rails session under the phone cookie" do
    it "is not written, and Warden is not called, by any API route (T4)" do
      html_sign_in!
      phone_sign_in!(phone_user)
      credential = cookies[phone_cookie_name]
      csrf = OrganizationAccess::ApiTokens.phone_csrf_token(credential)
      stray = realm_actions.filter_map do |verb, path, controller, action|
        ApiSession.update_all(revoked_at: nil, revoked_reason: nil)
        hold_phone_cookie(credential)
        calls = []
        %i[authenticate authenticate! set_user logout].each do |name|
          allow_any_instance_of(Warden::Proxy).to receive(name) { calls << name }
        end
        begin
          public_send(verb, path, headers: phone_write_headers(csrf), as: :json)
        rescue StandardError => e
          next "#{verb} #{path}: #{e.class}" unless e.is_a?(ActionController::ParameterMissing)
        end
        # A plain 401 is an endpoint's own "not authorized" (payroll reports).
        ended = response.status == 401 && response.body.include?("auth.api_session_ended")
        "#{verb} #{path} (#{controller}##{action}): #{response.status} #{calls} #{html_cookie_lines}" if calls.any? || html_cookie_lines.any? || ended
      end
      expect(realm_actions.size).to be > 100
      expect(stray).to be_empty, stray.join("\n")
    end

    it "refuses an unknown cookie on every API route that is not public, without a session cookie" do
      html_sign_in!
      stray = realm_actions.filter_map do |verb, path, controller, action|
        hold_phone_cookie
        public_send(verb, path, headers: phone_browser_headers, as: :json)
        code = response.parsed_body.dig("error", "details", 0, "code") if response.media_type == "application/json"
        next if response.status == 401 && code == "auth.api_session_ended" && html_cookie_lines.empty?

        "#{verb} #{path} (#{controller}##{action}): #{response.status} #{code}"
      end
      expect(stray).to be_empty, stray.join("\n")
    end

    it "survives every way out of an action (T87)" do
      exits = {
        "raise" => -> { raise "boom" }, "throw" => -> { throw :warden, scope: :user }, "head" => -> { head :no_content },
        "send_data" => -> { send_data "x", filename: "x.txt" }, "404" => -> { raise ActiveRecord::RecordNotFound },
        "403" => -> { raise Pundit::NotAuthorizedError }
      }
      exits.each do |name, exit_with|
        run = lambda do
          stub_me do
            session[:locale]
            session[:planted] = name
            instance_exec(&exit_with)
          end
          me
        end
        cookies.to_hash.each_key { |key| cookies.delete(key) }
        travel 1.hour # past the hourly limit of codes per number
        html_sign_in!
        run.call
        control = html_cookie_lines
        expect(control).not_to be_empty, "control #{name}: the HTML session should have been written"

        phone_sign_in!(phone_user)
        run.call
        expect(html_cookie_lines).to be_empty, name
      end
      cookies.delete(phone_cookie_name)
      expect(html_signed_in?).to be(true)
    end

    it "refuses code that would use the HTML session (T90)" do
      phone_sign_in!(phone_user)
      errors = []
      allow(Rails.error).to receive(:report) { |error, **| errors << error.class }
      calls = [ -> { sign_in(User.first) }, -> { sign_out(:user) }, -> { sign_out_all_scopes },
                -> { bypass_sign_in(User.first) }, -> { reset_session } ]
      calls.each do |call|
        stub_me { instance_exec(&call) }
        me
        expect(response).to have_http_status(:internal_server_error)
        expect_no_html_cookies
      end
      expect(errors).to eq([ Api::PhoneCookieRealm::HtmlSessionAccess ] * calls.size)
    end

    describe "callbacks that run before the realm's own (T88, T98)" do
      around do |example|
        original = Api::V1::MeController.__callbacks
        example.run
      ensure
        Api::V1::MeController.__callbacks = original
      end

      def prepend_to_me(&block) = Api::V1::MeController.prepend_before_action(&block)

      it "see B, or nobody, and never A" do
        html_sign_in!
        phone_sign_in!(phone_user)
        seen = []
        prepend_to_me { seen << current_user&.id }
        me
        get "/api/v1/me", headers: { "Origin" => "https://evil.example" }, as: :json
        expect(seen).to eq([ phone_user.id, nil ])
      end

      it "can halt or raise without a session cookie, and are logged without A" do
        html_sign_in!
        hold_phone_cookie
        payloads = []
        subscriber = ActiveSupport::Notifications.subscribe("process_action.action_controller") { |*, payload| payloads << payload }
        prepend_to_me do
          session[:locale]
          params[:halt] ? head(:too_many_requests) : raise("boom")
        end
        get "/api/v1/me?halt=1", as: :json
        expect(response).to have_http_status(:too_many_requests)
        expect_no_html_cookies
        me
        expect(response).to have_http_status(:internal_server_error)
        expect_no_html_cookies
        expect(payloads.map { |payload| payload[:user_id] }).to eq([ nil, nil ])
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end
    end
  end

  describe "an inactive account (T73)" do
    before do
      html_sign_in!
      phone_sign_in!(phone_user)
      phone_sql("UPDATE users SET active = false WHERE id = ?", phone_user.id) # no hook revokes the session
    end

    def untouched = User.order(:id).pluck(:id, :remember_created_at, :updated_at)

    it "is refused without any Devise hook: A stays signed in and remembered" do
      expect { me }.not_to(change { untouched })
      expect_phone_session_ended
      expect(html_signed_in?).to be(true)
    end

    it "is refused even if the authenticator let it through" do
      user = User.find(phone_user.id)
      result = OrganizationAccess::ApiTokens::CookieAuthenticator::Result.new(user: user, session: ApiSession.last)
      allow(OrganizationAccess::ApiTokens::CookieAuthenticator).to receive(:call).and_return(result)
      expect { me }.not_to(change { untouched })
      expect_phone_session_ended
    end

    it "control: Devise's own check deletes A's remember-me cookie" do
      cookies.delete(phone_cookie_name)
      inactive = User.find(phone_user.id)
      stub_me { request.env["warden"].set_user(inactive, scope: :user, store: false) }
      me
      expect(html_cookie_lines.grep(/\Aremember_user_token=;/)).not_to be_empty
    end
  end

  describe "other sign-in methods ignore the phone cookie (T12, T16, T17)" do
    it "keeps the CSRF endpoint, password login, tokens and Bearer requests working" do
      hold_phone_cookie
      get "/api/v1/auth/csrf", as: :json
      expect(response).to have_http_status(:ok)

      post "/api/v1/auth/login", params: { login: html_user.email, password: "secret-pass-1" }, as: :json
      expect(response).to have_http_status(:ok)
      post "/api/v1/auth/tokens", params: { login: html_user.email, password: "secret-pass-1", device: { platform: "ios" } }, as: :json
      bearer = { "Authorization" => "Bearer #{data.fetch('access_token')}" }
      expect(set_cookie_lines.grep(/\A#{phone_cookie_name}=/)).to be_empty

      phone_sign_in!(phone_user)
      get "/api/v1/me", headers: bearer, as: :json
      expect(data.dig("user", "id")).to eq(html_user.id)
      expect(data["session"]).to include("realm" => "token")
      get "/api/v1/me", headers: { "Authorization" => "Bearer wpa_invalid" }, as: :json
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["WWW-Authenticate"]).to include("invalid_token")
      delete "/api/v1/auth/sessions", headers: bearer, as: :json # a write: Bearer needs no CSRF token
      expect(response).to have_http_status(:ok)
    end

    it "keeps email one-time-code sign-in creating the HTML session" do
      allow(OrganizationAccess::Identity::SignInMethods).to receive(:email_otp_enabled?).and_return(true)
      html_user.update_column(:email_status, "legacy")
      hold_phone_cookie
      perform_enqueued_jobs { post "/api/v1/auth/email_otp", params: { email: html_user.email }, as: :json }
      post "/api/v1/auth/email_otp/session", params: { challenge_token: data["challenge_token"],
                                                       otp_code: otp_code_sent_to(html_user.email) }, as: :json
      expect(response).to have_http_status(:ok)
      cookies.delete(phone_cookie_name)
      expect(html_signed_in?).to be(true)
    end
  end

  describe "credentials do not work in each other's place (T13, T33)" do
    it "refuses a cookie value as a Bearer token, and a token in the cookie" do
      phone_sign_in!(phone_user)
      credential = cookies[phone_cookie_name]
      cookies.delete(phone_cookie_name)
      get "/api/v1/me", headers: { "Authorization" => "Bearer #{credential}" }, as: :json
      expect(response).to have_http_status(:unauthorized)

      pair = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: html_user.id, device: { platform: "ios" })
      hold_phone_cookie(pair.access_token)
      me
      expect_phone_session_ended
    end

    it "refuses them even past the prefix check" do
      phone_sign_in!(phone_user)
      row = ApiAccessToken.last
      token = OrganizationAccess::ApiTokens.generate("wpa_")
      expect(OrganizationAccess::ApiTokens.digest(token)).not_to eq(OrganizationAccess::ApiTokens.cookie_digest(token))
      row.update_columns(token_digest: OrganizationAccess::ApiTokens.digest(token), expires_at: 1.hour.from_now)
      expect(OrganizationAccess::ApiTokens::Authenticator.call(token: token)).to be_nil # transport is 'cookie'

      pair = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: html_user.id, device: { platform: "ios" })
      value = OrganizationAccess::ApiTokens.generate("wpc_")
      pair.session.access_tokens.sole.update_columns(token_digest: OrganizationAccess::ApiTokens.cookie_digest(value))
      expect(OrganizationAccess::ApiTokens::CookieAuthenticator.call(credential: value)).to be_nil # transport is 'bearer'
    end
  end

  it "logs B, or nobody, but never A (T91)" do
    html_sign_in!
    phone_sign_in!(phone_user)
    payloads = []
    subscriber = ActiveSupport::Notifications.subscribe("process_action.action_controller") { |*, payload| payloads << payload }
    me
    hold_phone_cookie
    me
    me
    expect(payloads.map { |payload| payload.slice(:user_id, :auth_realm) }).to eq(
      [ { user_id: phone_user.id, auth_realm: "api_cookie" }, { user_id: nil, auth_realm: "api_cookie" },
        { user_id: html_user.id, auth_realm: "cookie" } ]
    )
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  # The web client names the realm (X-WorkPulse-Auth-Realm) on every API request
  # of a phone sign-in. The phone cookie ends with the browser; the HTML
  # "remember me" cookie does not.
  describe "a request that names the phone realm" do
    let(:marker) { { Api::PhoneCookieRealm::REALM_HEADER => "api_cookie" } }

    def restart_browser!
      cookies.delete("_work_pulse_session")
      cookies.delete(phone_cookie_name)
    end

    # A cookie that was sent is cleared; with none, there is nothing to clear.
    def expect_not_html_user
      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body.dig("error", "details", 0, "code")).to eq("auth.api_session_ended")
      expect_no_html_cookies
      expect(set_cookie_lines.grep(/\A#{Regexp.escape(phone_cookie_name)}=[^;]/)).to be_empty
      expect(response.body).not_to include(html_user.email)
      expect(response.body).not_to include(%("id":#{html_user.id}))
    end

    it "answers as the phone user while the cookie is valid, and never as A after a browser restart" do
      html_sign_in!
      phone_sign_in!(phone_user)
      get "/api/v1/me", headers: marker, as: :json
      expect(data.dig("user", "id")).to eq(phone_user.id)

      restart_browser!
      get "/api/v1/me", headers: marker, as: :json
      expect_not_html_user
      post "/api/v1/shifts", params: { shift: { name: "X" } }, headers: phone_browser_headers.merge(marker), as: :json
      expect(response).to have_http_status(:unauthorized)
      expect(html_signed_in?).to be(true) # A's own HTML session is untouched
    end

    it "control: without the header the restarted browser is answered as A (the old behaviour)" do
      html_sign_in!
      phone_sign_in!(phone_user)
      restart_browser!
      get "/api/v1/me", as: :json
      expect(data.dig("user", "id")).to eq(html_user.id)
    end

    it "control: if the header were ignored, the restarted browser would be answered as A" do
      allow_any_instance_of(Api::V1::MeController).to receive(:phone_realm_requested?).and_return(false)
      html_sign_in!
      phone_sign_in!(phone_user)
      restart_browser!
      get "/api/v1/me", headers: marker, as: :json
      expect(data.dig("user", "id")).to eq(html_user.id)
    end

    it "refuses an expired, malformed, unknown or revoked cookie without falling back to A" do
      html_sign_in!
      phone_sign_in!(phone_user)
      credential = cookies[phone_cookie_name]
      { "malformed" => -> { hold_phone_cookie("not a credential") },
        "unknown"   => -> { hold_phone_cookie("wpc_#{SecureRandom.urlsafe_base64(32)}") },
        "revoked"   => lambda {
          hold_phone_cookie(credential)
          OrganizationAccess::ApiTokens::Revoker.revoke!(session: ApiSession.last, reason: :logout, actor: phone_user)
        },
        "expired"   => lambda {
          hold_phone_cookie(credential)
          ApiSession.update_all(revoked_at: nil, revoked_reason: nil, idle_expires_at: 1.minute.ago)
        } }.each do |name, prepare|
        prepare.call
        get "/api/v1/me", headers: marker, as: :json
        expect(response.status).to eq(401), name
        expect_not_html_user
        expect(set_cookie_lines.grep(/\A#{Regexp.escape(phone_cookie_name)}=;/).size).to eq(1), name
      end
    end

    it "ignores a Bearer token: the phone cookie or nothing" do
      html_sign_in!
      pair = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: html_user.id, device: { platform: "ios", install_id: "x" })
      get "/api/v1/me", headers: marker.merge("Authorization" => "Bearer #{pair.access_token}"), as: :json
      expect_not_html_user

      phone_sign_in!(phone_user)
      get "/api/v1/me", headers: marker.merge("Authorization" => "Bearer #{pair.access_token}"), as: :json
      expect(data.dig("user", "id")).to eq(phone_user.id)
      get "/api/v1/me", headers: { "Authorization" => "Bearer #{pair.access_token}" }, as: :json # unchanged without it
      expect(data.dig("user", "id")).to eq(html_user.id)
    end

    it "refuses every API route that is not public, without a phone cookie, and never answers as A" do
      html_sign_in!
      stray = realm_actions.filter_map do |verb, path, controller, action|
        public_send(verb, path, headers: phone_browser_headers.merge(marker), as: :json)
        code = response.parsed_body.dig("error", "details", 0, "code") if response.media_type == "application/json"
        next if response.status == 401 && code == "auth.api_session_ended" && html_cookie_lines.empty? &&
                !response.body.include?(html_user.email)

        "#{verb} #{path} (#{controller}##{action}): #{response.status} #{code}"
      end
      expect(realm_actions.size).to be > 100
      expect(stray).to be_empty, stray.join("\n")
    end

    it "leaves public actions, HTML sign-in and HTML pages as they were" do
      get "/api/v1/auth/csrf", headers: marker, as: :json
      expect(response).to have_http_status(:ok)
      html_sign_in!
      get "/", headers: marker
      expect(response).to have_http_status(:ok)
      expect(html_cookie_lines.grep(/=;/)).to be_empty
    end
  end

  describe "the cookie itself (T79, T102)" do
    it "is host-only, HTTPS-only and strict in production, when set and when cleared" do
      production = "production".inquiry
      allow(Api::PhoneCookieRealm).to receive_messages(cookie_name: Api::PhoneCookieRealm.cookie_name(env: production),
                                                       cookie_attributes: Api::PhoneCookieRealm.cookie_attributes(env: production))
      https!
      token, code = request_phone_code(phone_user.phone_number)
      verify_phone_session(token, code)
      expect(set_cookie_lines.sole).to match(/\A__Host-wp_phone_session=wpc_[\w-]+; path=\/; secure; httponly; samesite=strict\z/i)

      delete "/api/v1/auth/phone_otp/session", headers: phone_write_headers(data["csrf_token"]), as: :json
      expect(set_cookie_lines.sole).to match(/\A__Host-wp_phone_session=; path=\/; max-age=0; expires=[^;]+; secure; httponly; samesite=strict\z/i)
    end

    it "is refused when its name is sent twice" do
      phone_sign_in!(phone_user)
      header = "#{phone_cookie_name}=#{cookies[phone_cookie_name]}"
      get "/api/v1/me", headers: { "Cookie" => header }, as: :json
      expect(response).to have_http_status(:ok)
      get "/api/v1/me", headers: { "Cookie" => "#{header}; #{phone_cookie_name}=wpc_planted" }, as: :json
      expect_phone_session_ended
    end

    it "is recognised only under its own environment's name" do
      expect(Api::PhoneCookieRealm.cookie_name(env: "production".inquiry)).to eq("__Host-wp_phone_session")
      expect(Api::PhoneCookieRealm.cookie_name(env: "development".inquiry)).to eq("wp_phone_session")
    end
  end
end
