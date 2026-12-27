require "rails_helper"

# Google Sign-In API (docs/architecture/google_sign_in.md §10; G-1…G-6).
# Google is simulated with a local signing key (spec/support/google_sign_in_helpers.rb).
RSpec.describe "Google Sign-In API", type: :request do
  include_context "google sign-in"

  let(:business) { create(:business) }
  let(:password) { "secret-pass-1" }
  let(:user) { create(:user, business: business, email: "staff@example.com", password: password, password_confirmation: password) }

  def json = JSON.parse(response.body)

  def sign_in_nonce
    post "/api/v1/auth/google/nonce", params: { purpose: "sign_in" }, as: :json
    expect(response).to have_http_status(:created)
    json.dig("data", "nonce")
  end

  def google_session(sub: "google-sub-1", nonce: sign_in_nonce, headers: {}, **claims)
    post "/api/v1/auth/google/session", params: { id_token: google_id_token(nonce: nonce, sub: sub, **claims), nonce: nonce },
                                        headers: headers, as: :json
  end

  def google_tokens(sub: "google-sub-1", nonce: sign_in_nonce, **claims)
    post "/api/v1/auth/google/tokens",
         params: { id_token: google_id_token(nonce: nonce, sub: sub, **claims), nonce: nonce,
                   device: { name: "Pixel", platform: "android", app_version: "2.0.0", install_id: SecureRandom.uuid } },
         as: :json
  end

  def password_login
    post "/api/v1/auth/login", params: { login: user.email, password: password }, as: :json
  end

  def comparable_error = json.except("request_id")

  def with_forgery_protection
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    yield
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  describe "POST /api/v1/auth/google/nonce" do
    it "issues a single-use sign-in nonce, never cached" do
      post "/api/v1/auth/google/nonce", params: { purpose: "sign_in" }, as: :json
      expect(response).to have_http_status(:created)
      expect(json["data"]).to include("purpose" => "sign_in", "nonce" => a_string_matching(/\A[\w-]{40,}\z/))
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    it "needs a signed-in user for a link nonce" do
      post "/api/v1/auth/google/nonce", params: { purpose: "link" }, as: :json
      expect(response).to have_http_status(:unauthorized)
      expect(json.dig("error", "code")).to eq("unauthenticated")
    end

    it "refuses an unknown purpose" do
      post "/api/v1/auth/google/nonce", params: { purpose: "admin" }, as: :json
      expect(response).to have_http_status(:bad_request)
    end
  end

  describe "POST /api/v1/auth/google/session (cookie realm)" do
    before { link_google!(user) }

    it "signs in with the same session and payload as the password login, then logs out" do
      password_login
      expected_payload = json["data"]
      delete "/api/v1/auth/logout", as: :json

      google_session
      expect(response).to have_http_status(:ok)
      expect(json.dig("data", "user")).to eq(expected_payload)
      expect(response.headers["Set-Cookie"].to_s).to include("_session")

      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:ok)
      expect(json.dig("data", "id") || json.dig("data", "user", "id")).to eq(user.id)

      delete "/api/v1/auth/logout", as: :json
      expect(response).to have_http_status(:ok)
      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    it "keeps the browser login-CSRF rule of the password login" do
      nonce = sign_in_nonce
      with_forgery_protection do
        google_session(nonce: nonce, headers: { "Origin" => "http://www.example.com", "Sec-Fetch-Site" => "same-origin" })
      end
      expect(response).to have_http_status(:forbidden)
      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    # G-3 still holds for every token and nonce problem. Account outcomes after
    # a VALID token are explicit since 2026-12-19 (auto_link_spec.rb).
    it "answers every token or nonce refusal with one identical 401 (G-3)" do
      bodies = []
      google_session(aud: "someone-else.apps.googleusercontent.com") # wrong audience
      bodies << [ response.status, comparable_error ]
      google_session(iss: "https://evil.example.com")            # wrong issuer
      bodies << [ response.status, comparable_error ]
      google_session(exp: 1.minute.ago.to_i, iat: 2.hours.ago.to_i) # expired
      bodies << [ response.status, comparable_error ]
      google_session(nonce: "never-issued")                      # invalid nonce
      bodies << [ response.status, comparable_error ]
      google_session(kid: "unknown-kid")                         # unknown signing key
      bodies << [ response.status, comparable_error ]

      expect(bodies.map(&:first).uniq).to eq([ 401 ])
      expect(bodies.map(&:last).uniq.size).to eq(1)
      expect(bodies.first.last.dig("error", "message")).to eq("Invalid credentials")
    end

    it "refuses a replayed ID token" do
      nonce = sign_in_nonce
      token = google_id_token(nonce: nonce)
      post "/api/v1/auth/google/session", params: { id_token: token, nonce: nonce }, as: :json
      expect(response).to have_http_status(:ok)
      delete "/api/v1/auth/logout", as: :json
      post "/api/v1/auth/google/session", params: { id_token: token, nonce: nonce }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    it "refuses a token whose nonce claim differs from the nonce sent" do
      nonce = sign_in_nonce
      post "/api/v1/auth/google/session", params: { id_token: google_id_token(nonce: "something-else"), nonce: nonce }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    it "refuses a suspended account and one pending activation explicitly, without a session" do
      user.update!(active: false)
      google_session
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "details", 0, "code")).to eq("auth.account_inactive")

      pending = create(:user, business: business)
      pending.update_column(:encrypted_password, "")
      link_google!(pending, sub: "pending-sub")
      google_session(sub: "pending-sub")
      expect(response).to have_http_status(:unprocessable_content)
      # The business has not switched on one-time-code activation (R1: availability follows its configuration).
      expect(json.dig("error", "details", 0)).to include("code" => "auth.account_pending_activation",
                                                         "next_steps" => [ { "action" => "activate_account", "available" => false } ])
      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    it "never offers self-service activation for a pending account (retired 2026-12-27: invitation only)" do
      pending = create(:user, business: enable_otp_flow(business, :account_activation))
      pending.update_column(:encrypted_password, "")
      link_google!(pending, sub: "pending-sub")
      google_session(sub: "pending-sub")
      expect(json.dig("error", "details", 0, "next_steps")).to eq([ { "action" => "activate_account", "available" => false } ])
    end

    it "answers 503 with Retry-After when Google's keys are unreachable" do
      OrganizationAccess::Identity::Google::KeySet.shared =
        OrganizationAccess::Identity::Google::KeySet.new(fetcher: -> { raise OrganizationAccess::Identity::Google::KeySet::FetchFailed })
      google_session
      expect(response).to have_http_status(:service_unavailable)
      expect(response.headers["Retry-After"]).to eq("30")
      expect(json["error"]).to include("code" => "service_unavailable")
      expect(json.dig("error", "details", 0, "code")).to eq("google.unavailable")
      expect(json.dig("error", "message")).not_to include("password") # R2: password login is deprecated
    end

    it "does not create an account or a workspace for a new Google user, and points to onboarding" do
      expect { google_session(sub: "brand-new", email: "new.person@gmail.com") }
        .not_to change { [ User.count, Business.count, ExternalIdentity.count ] }
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "details", 0, "code")).to eq("auth.no_account")
      expect(json.dig("error", "details", 0, "next_steps").map { |s| s["action"] }).to eq(%w[join_workspace create_workspace])
      expect(RegistrationRequest.count).to eq(0)
    end
  end

  describe "POST /api/v1/auth/google/tokens (token realm)" do
    before { link_google!(user) }

    it "issues the same token body as /auth/tokens; refresh and logout work unchanged" do
      post "/api/v1/auth/tokens", params: { login: user.email, password: password }, as: :json
      password_keys = json["data"].keys.sort

      google_tokens
      expect(response).to have_http_status(:created)
      data = json["data"]
      expect(data.keys.sort).to eq(password_keys)
      expect(data["user"]["id"]).to eq(user.id)
      expect(response.headers["Set-Cookie"].to_s).not_to include("_session")
      expect(ApiSession.order(:created_at).last).to have_attributes(user: user, device_platform: "android")

      get "/api/v1/auth/sessions", headers: { "Authorization" => "Bearer #{data['access_token']}" }
      expect(response).to have_http_status(:ok)

      post "/api/v1/auth/tokens/refresh", params: { refresh_token: data["refresh_token"] }, as: :json
      expect(response).to have_http_status(:ok)
      access = json.dig("data", "access_token")

      delete "/api/v1/auth/tokens/current", headers: { "Authorization" => "Bearer #{access}" }
      expect(response).to have_http_status(:ok)
      get "/api/v1/auth/sessions", headers: { "Authorization" => "Bearer #{access}" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "is revoked by a password change like every API session" do
      google_tokens
      access = json.dig("data", "access_token")
      user.update!(password: "a-new-pass-2", password_confirmation: "a-new-pass-2")
      get "/api/v1/auth/sessions", headers: { "Authorization" => "Bearer #{access}" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "issues no tokens for a Google account without a Work Pulse account" do
      google_tokens(sub: "nobody")
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "details", 0, "code")).to eq("auth.no_account")
      expect(ApiSession.count).to eq(0)
    end

    it "does not exist while API tokens are disabled" do
      allow(OrganizationAccess::ApiTokens).to receive(:enabled?).and_return(false)
      google_tokens
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "linking and unlinking (/api/v1/me/external_identities)" do
    def link_nonce
      post "/api/v1/auth/google/nonce", params: { purpose: "link" }, as: :json
      json.dig("data", "nonce")
    end

    def link(sub: "google-sub-1", password: self.password, nonce: link_nonce, **claims)
      post "/api/v1/me/external_identities/google",
           params: { id_token: google_id_token(nonce: nonce, sub: sub, **claims), nonce: nonce, password: password }, as: :json
    end

    before { password_login }

    it "links after password re-entry, lists it, signs in with it, and unlinks keeping the session" do
      link(email: "staff.google@gmail.com")
      expect(response).to have_http_status(:created)
      expect(json["data"]).to include("provider" => "google", "email" => "staff.google@gmail.com")

      get "/api/v1/me/external_identities", as: :json
      expect(json["data"].map { |i| i["provider"] }).to eq([ "google" ])

      delete "/api/v1/auth/logout", as: :json
      google_session
      expect(response).to have_http_status(:ok)

      delete "/api/v1/me/external_identities/google", params: { password: password }, as: :json
      expect(response).to have_http_status(:ok)
      expect(json["data"]).to eq("provider" => "google", "unlinked" => true)

      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:ok) # requirement 2: the session survives
      get "/api/v1/me/external_identities", as: :json
      expect(json["data"]).to eq([])

      delete "/api/v1/auth/logout", as: :json
      google_session
      expect(response).not_to have_http_status(:ok)
      expect(ExternalIdentity.live.count).to eq(0)
      password_login
      expect(response).to have_http_status(:ok) # password sign-in still works
    end

    it "requires a signed-in session" do
      delete "/api/v1/auth/logout", as: :json
      post "/api/v1/me/external_identities/google", params: { id_token: "x", nonce: "y", password: password }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    it "refuses a wrong password, an unverified email and a used nonce" do
      link(password: "wrong")
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "details", 0, "code")).to eq("google.password_invalid")

      link(email_verified: false)
      expect(json.dig("error", "details", 0, "code")).to eq("google.email_unverified")

      nonce = link_nonce
      link(nonce: nonce)
      expect(response).to have_http_status(:created)
      delete "/api/v1/me/external_identities/google", params: { password: password }, as: :json
      link(nonce: nonce)
      expect(json.dig("error", "details", 0, "code")).to eq("google.token_invalid")
    end

    it "refuses a Google account linked to someone else with 409" do
      link_google!(create(:user, business: create(:business)))
      link
      expect(response).to have_http_status(:conflict)
      expect(json.dig("error", "details", 0, "code")).to eq("google.already_linked")
    end

    it "answers 404 when unlinking with nothing linked" do
      delete "/api/v1/me/external_identities/google", params: { password: password }, as: :json
      expect(response).to have_http_status(:not_found)
      expect(json.dig("error", "details", 0, "code")).to eq("google.not_linked")
    end

    it "needs the CSRF token for a browser cookie write (link)" do
      with_forgery_protection do
        post "/api/v1/me/external_identities/google", params: { id_token: "x", nonce: "y", password: password },
                                                      headers: { "Origin" => "http://www.example.com" }, as: :json
      end
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "explicit activation (G-6)" do
    it "answers 404 on every Google endpoint while disabled" do
      allow(OrganizationAccess::Identity::Google).to receive(:enabled?).and_return(false)
      post "/api/v1/auth/google/nonce", params: { purpose: "sign_in" }, as: :json
      expect(response).to have_http_status(:not_found)
      post "/api/v1/auth/google/session", params: { id_token: "x", nonce: "y" }, as: :json
      expect(response).to have_http_status(:not_found)
      post "/api/v1/auth/google/tokens", params: { id_token: "x", nonce: "y" }, as: :json
      expect(response).to have_http_status(:not_found)
      password_login
      get "/api/v1/me/external_identities", as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "is disabled without client ids" do
      allow(OrganizationAccess::Identity::Google).to receive(:client_ids).and_return([])
      expect(OrganizationAccess::Identity::Google.enabled?).to be(false)
    end

    # The production configuration shape (config/google_sign_in.yml production
    # block + GOOGLE_SIGN_IN_CLIENT_IDS from the server's .env; DEPLOY.md §6c).
    context "configured as production" do
      let(:production_web_client) { "914158317178-hv85hs1q0mu4qkng9o7vsocree2u0fe3.apps.googleusercontent.com" }

      around do |example|
        previous = ENV["GOOGLE_SIGN_IN_CLIENT_IDS"]
        example.run
      ensure
        previous ? ENV["GOOGLE_SIGN_IN_CLIENT_IDS"] = previous : ENV.delete("GOOGLE_SIGN_IN_CLIENT_IDS")
      end

      before do
        allow(OrganizationAccess::Identity::Google).to receive(:config).and_return(enabled: true, client_ids: [])
        link_google!(user)
      end

      it "signs a linked account in with an ID token for the 3asb web client, and only for that client" do
        ENV["GOOGLE_SIGN_IN_CLIENT_IDS"] = production_web_client

        google_session(aud: "test-web-client.apps.googleusercontent.com", azp: "test-web-client.apps.googleusercontent.com")
        expect(response).to have_http_status(:unauthorized)

        google_session(aud: production_web_client, azp: production_web_client)
        expect(response).to have_http_status(:ok)
        expect(json.dig("data", "user", "id")).to eq(user.id)
      end

      it "answers 404 on every Google endpoint while GOOGLE_SIGN_IN_CLIENT_IDS is unset" do
        ENV.delete("GOOGLE_SIGN_IN_CLIENT_IDS")
        post "/api/v1/auth/google/nonce", params: { purpose: "sign_in" }, as: :json
        expect(response).to have_http_status(:not_found)
        post "/api/v1/auth/google/session", params: { id_token: "x", nonce: "y" }, as: :json
        expect(response).to have_http_status(:not_found)
        password_login
        expect(response).to have_http_status(:ok)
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

    it "limits Google sign-in attempts per IP (20 / 5 minutes)" do
      20.times { post "/api/v1/auth/google/session", params: { id_token: "x", nonce: "y" }, as: :json }
      expect(response).to have_http_status(:unauthorized)
      post "/api/v1/auth/google/session", params: { id_token: "x", nonce: "y" }, as: :json
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Retry-After"]).to eq("300")
    end

    it "limits nonce issue per IP (30 / 15 minutes)" do
      30.times { post "/api/v1/auth/google/nonce", params: { purpose: "sign_in" }, as: :json }
      post "/api/v1/auth/google/nonce", params: { purpose: "sign_in" }, as: :json
      expect(response).to have_http_status(:too_many_requests)
    end

    it "limits link / unlink attempts per user (10 / 15 minutes)" do
      password_login
      10.times { delete "/api/v1/me/external_identities/google", params: { password: "wrong" }, as: :json }
      delete "/api/v1/me/external_identities/google", params: { password: "wrong" }, as: :json
      expect(response).to have_http_status(:too_many_requests)
    end
  end

  describe "logging" do
    it "filters the ID token, nonce and password from request parameter logs" do
      filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      filtered = filter.filter("id_token" => "eyJ.secret", "nonce" => "n-1", "password" => "pw", "purpose" => "sign_in")
      expect(filtered).to eq("id_token" => "[FILTERED]", "nonce" => "[FILTERED]", "password" => "[FILTERED]",
                             "purpose" => "sign_in")
    end
  end

  describe "existing authentication (regression)" do
    it "keeps the password login and refuses a Google ID token as a password" do
      link_google!(user)
      password_login
      expect(response).to have_http_status(:ok)
      delete "/api/v1/auth/logout", as: :json
      post "/api/v1/auth/login", params: { login: user.email, password: google_id_token(nonce: "n") }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    it "does not accept a Google ID token as a Bearer API token" do
      get "/api/v1/me", headers: { "Authorization" => "Bearer #{google_id_token(nonce: 'n')}" }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
