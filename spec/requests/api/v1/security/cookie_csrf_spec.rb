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
      expect(write_routes.size).to eq(59)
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
