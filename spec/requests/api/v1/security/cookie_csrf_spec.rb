require "rails_helper"

# Cookie-authenticated /api/v1 writes and CSRF.
#
# Forgery protection is switched on for these examples (it is off in the test
# environment by default and on in Production).
RSpec.describe "API v1 — cookie session CSRF", type: :request do
  let(:business) { create(:business) }
  let(:owner)    { create(:user, :owner, business: business, password: "secret-pass-1", password_confirmation: "secret-pass-1") }

  # What a browser on another site sends with a forged request.
  let(:cross_site) { { "Origin" => "https://evil.example", "Sec-Fetch-Site" => "cross-site" } }

  around do |example|
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    example.run
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  # The masked token a page of this session carries (csrf_meta_tags).
  def session_csrf_token
    get "/"
    response.body[/<meta name="csrf-token" content="([^"]+)"/, 1].tap { |token| raise "no csrf meta tag" if token.nil? }
  end

  def create_shift(headers = {})
    post "/api/v1/shifts", params: { shift: { name: "Forged", shift_type: "fixed_time", start_time: "09:00",
                                              end_time: "17:00", required_hours: 8 } },
                           headers: headers, as: :json
  end

  def still_signed_in?
    get "/api/v1/attendance/today", as: :json
    response.status != 401
  end

  describe "a cookie session" do
    before { sign_in owner }

    it "refuses a write with no CSRF token and writes nothing" do
      expect { create_shift(cross_site) }.not_to change(Shift, :count)
      expect(response).to have_http_status(:forbidden)
    end

    it "refuses a write with an invalid CSRF token and writes nothing" do
      session_csrf_token
      expect { create_shift(cross_site.merge("X-CSRF-Token" => "forged-token")) }.not_to change(Shift, :count)
      expect(response).to have_http_status(:forbidden)
    end

    it "refuses a forged logout and keeps the session" do
      delete "/api/v1/auth/logout", headers: cross_site, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(still_signed_in?).to be(true)
    end

    it "accepts a write with the session's valid CSRF token" do
      token = session_csrf_token

      expect { create_shift("X-CSRF-Token" => token) }.to change(Shift, :count).by(1)
      expect(response).to have_http_status(:created)
    end

    it "accepts the token as the authenticity_token parameter too" do
      token = session_csrf_token

      post "/api/v1/shifts", params: { authenticity_token: token,
                                       shift: { name: "Form", shift_type: "fixed_time", start_time: "09:00",
                                                end_time: "17:00", required_hours: 8 } },
                             headers: cross_site.except("Origin")
      expect(response).to have_http_status(:created)
    end

    it "answers a refused write in the legacy envelope with the CSRF message, and logs it" do
      allow(Rails.logger).to receive(:warn).and_call_original

      create_shift(cross_site)

      expect_legacy_error(:forbidden, message: I18n.t("api.errors.csrf_refused"))
      expect(Rails.logger).to have_received(:warn).with(a_string_including('"event":"api.csrf_refused"'))
    end

    it "still accepts a native client's cookie write without browser headers, and logs it" do
      allow(Rails.logger).to receive(:warn).and_call_original

      expect { create_shift }.to change(Shift, :count).by(1)
      expect(response).to have_http_status(:created)
      expect(Rails.logger).to have_received(:warn).with(a_string_including('"event":"api.cookie_write_without_csrf"'))
    end

    it "refuses a same-site browser write without a token (Sec-Fetch-Site only)" do
      expect { create_shift("Sec-Fetch-Site" => "same-site") }.not_to change(Shift, :count)
      expect(response).to have_http_status(:forbidden)
    end

    # Each header alone marks a browser; ordinary page JavaScript can neither
    # set nor remove Origin or Sec-Fetch-* (forbidden request headers).
    {
      "Origin only (cross-site)"                 => { "Origin" => "https://evil.example" },
      "Origin only (sibling subdomain)"          => { "Origin" => "https://other.example.com" },
      "Origin: null (sandboxed / privacy mode)"  => { "Origin" => "null" },
      "Sec-Fetch-Site only (cross-site)"         => { "Sec-Fetch-Site" => "cross-site" },
      "Sec-Fetch-Site: same-site (sibling)"      => { "Sec-Fetch-Site" => "same-site",
                                                      "Origin" => "https://other.example.com" },
      "Sec-Fetch-Site: same-origin"              => { "Sec-Fetch-Site" => "same-origin" },
      "Sec-Fetch-Site: none"                     => { "Sec-Fetch-Site" => "none" },
      "Sec-Fetch-Mode only"                      => { "Sec-Fetch-Mode" => "cors" },
      "Sec-Fetch-Mode: navigate (form POST)"     => { "Sec-Fetch-Mode" => "navigate", "Sec-Fetch-Dest" => "document" }
    }.each do |label, headers|
      it "refuses a browser write with #{label} and no token" do
        expect { create_shift(headers) }.not_to change(Shift, :count)
        expect_legacy_error(:forbidden, message: I18n.t("api.errors.csrf_refused"))
      end
    end

    it "refuses a missing, an invalid and another session's token before the action runs" do
      other_token = session_csrf_token.tap { reset! }
      sign_in owner
      session_csrf_token
      expect_any_instance_of(Api::V1::ShiftsController).not_to receive(:create)

      [ {}, { "X-CSRF-Token" => "forged-token" }, { "X-CSRF-Token" => other_token },
        { "X-CSRF-Token" => "" } ].each do |token_header|
        create_shift(cross_site.merge(token_header))
        expect(response).to have_http_status(:forbidden)
      end
    end

    it "accepts a same-origin browser write that carries the session's token" do
      token = session_csrf_token

      expect { create_shift("Origin" => "http://www.example.com", "Sec-Fetch-Site" => "same-origin",
                            "Sec-Fetch-Mode" => "cors", "X-CSRF-Token" => token) }.to change(Shift, :count).by(1)
    end

    it "checks a form POST overridden to GET as a write: refused before any action runs" do
      expect_any_instance_of(Api::V1::ShiftsController).not_to receive(:index)

      expect do
        post "/api/v1/shifts", params: { _method: "get", shift: { name: "Forged" } },
                               headers: cross_site.merge("Accept" => "application/json")
      end.not_to change(Shift, :count)
      expect_legacy_error(:forbidden, message: I18n.t("api.errors.csrf_refused"))
    end

    it "logs a refusal without the token, the session cookie or the request payload" do
      token = session_csrf_token
      logged = []
      allow(Rails.logger).to receive(:warn).and_wrap_original { |original, line| logged << line.to_s; original.call(line) }

      post "/api/v1/shifts", params: { shift: { name: "Secret payload" } },
                             headers: cross_site.merge("X-CSRF-Token" => "#{token}x"), as: :json

      line = logged.grep(/api\.csrf_refused/).sole
      expect(JSON.parse(line).keys).to contain_exactly("event", "controller", "action", "user_id", "request_id")
      expect(line).not_to include(token, "Secret payload", "_work_pulse_session")
    end

    it "keeps reads working without a token" do
      get "/api/v1/shifts", headers: cross_site, as: :json

      expect(response).to have_http_status(:ok)
    end
  end

  # Every cookie-session write route of the staff realm (everything under
  # /api/v1 except the device-token punch) refuses a browser write without a
  # token before its action runs, whatever the ids in the path.
  describe "every staff write route" do
    write_routes = Rails.application.routes.routes.filter_map do |route|
      path = route.path.spec.to_s.delete_suffix("(.:format)")
      verb = route.verb.to_s
      next unless path.start_with?("/api/v1/") && %w[POST PATCH PUT DELETE].include?(verb)
      next if route.defaults[:controller] == "api/v1/punches"

      [ verb, path ]
    end.uniq

    it "covers the whole inventory" do
      expect(write_routes.size).to eq(152) # 59 + 6 branches + 11 ref data + 5 employees + 3 attendance + 2 payments + 4 review + 5 adjustment writes + 2 salary holds + 4 observations + 6 roles + 6 performance reviews + 6 receipt lifecycle + 3 receipt drafts + 5 Google Sign-In + 4 email one-time-code sign-in + 4 OTP challenge status + 5 phone one-time-code sign-in + 6 business directory / join requests + 6 account invitation
    end

    write_routes.each do |verb, path|
      it "refuses #{verb} #{path} from a browser without a token" do
        sign_in owner
        concrete = path.gsub(/:[a-z_]+/, "1")

        process verb.downcase.to_sym, concrete, params: {}, headers: cross_site, as: :json

        expect(response).to have_http_status(:forbidden)
        expect(JSON.parse(response.body)["message"]).to eq(I18n.t("api.errors.csrf_refused"))
      end
    end
  end

  it "answers an unauthenticated write 401 and writes nothing" do
    expect { create_shift(cross_site) }.not_to change(Shift, :count)
    expect(response).to have_http_status(:unauthorized)
  end

  def bearer_token
    post "/api/v1/auth/tokens", params: { login: owner.email, password: "secret-pass-1",
                                          device: { name: "Phone", platform: "ios", app_version: "1.0.0",
                                                    install_id: SecureRandom.uuid } }, as: :json
    JSON.parse(response.body).dig("data", "access_token")
  end

  it "accepts a Bearer-token write without any CSRF token" do
    access = bearer_token

    expect { create_shift("Authorization" => "Bearer #{access}") }.to change(Shift, :count).by(1)
    expect(response).to have_http_status(:created)
  end

  it "never asks a Bearer-token write for a CSRF token, even with browser headers and a cookie session" do
    access = bearer_token
    sign_in owner

    expect { create_shift(cross_site.merge("Authorization" => "Bearer #{access}")) }.to change(Shift, :count).by(1)
    expect(response).to have_http_status(:created)
  end

  it "does not fall back to the cookie session for an invalid Bearer token" do
    sign_in owner

    expect { create_shift(cross_site.merge("Authorization" => "Bearer wpa_not-a-real-token")) }
      .not_to change(Shift, :count)
    expect(response).to have_http_status(:unauthorized)
  end
end
