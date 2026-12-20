require "rails_helper"

# Authentication modernization (owner decision 2026-12-19;
# docs/architecture/authentication_modernization.md): Google first sign-in with
# automatic linking over HTTP, and the deprecated ordinary password login.
# The email one-time-code endpoints are covered by email_otp_sign_in_spec.rb.
RSpec.describe "Authentication modernization API", type: :request do
  include_context "google sign-in"

  let(:business) { create(:business) }
  let(:password) { "secret-pass-1" }
  let(:user) do
    create(:user, business: business, email: "staff.person@gmail.com", password: password,
                  password_confirmation: password).tap { |u| u.update_column(:email_status, "legacy") }
  end

  def json = JSON.parse(response.body)

  def sign_in_nonce
    post "/api/v1/auth/google/nonce", params: { purpose: "sign_in" }, as: :json
    json.dig("data", "nonce")
  end

  def google_session(sub: "google-sub-new", email: "staff.person@gmail.com", **claims)
    nonce = sign_in_nonce
    post "/api/v1/auth/google/session",
         params: { id_token: google_id_token(nonce: nonce, sub: sub, email: email, **claims), nonce: nonce }, as: :json
  end

  def google_tokens(sub: "google-sub-new", email: "staff.person@gmail.com", **claims)
    nonce = sign_in_nonce
    post "/api/v1/auth/google/tokens",
         params: { id_token: google_id_token(nonce: nonce, sub: sub, email: email, **claims), nonce: nonce,
                   device: { name: "Pixel", platform: "android", install_id: SecureRandom.uuid } }, as: :json
  end

  def with_authentication_config(**overrides)
    config = OrganizationAccess::Identity::SignInMethods.config.merge(overrides)
    allow(OrganizationAccess::Identity::SignInMethods).to receive(:config).and_return(config)
  end

  def enable_api_tokens
    allow(OrganizationAccess::ApiTokens).to receive(:enabled?).and_return(true)
  end

  describe "Continue with Google — first sign-in links automatically" do
    it "signs in to the cookie session without any one-time code, then reuses the link" do
      user
      expect { google_session }.not_to change(Verification::Challenge, :count)
      expect(response).to have_http_status(:ok)
      expect(json.dig("data", "user", "id")).to eq(user.id)
      expect(ExternalIdentity.live.where(user: user).count).to eq(1)
      expect(AuditLog.where(action: "external_identity_linked").sole.metadata).to include("link_method" => "verified_email_match")

      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:ok)
      delete "/api/v1/auth/logout", as: :json

      expect { google_session }.not_to change(ExternalIdentity, :count)
      expect(response).to have_http_status(:ok)
      expect(AuditLog.where(action: "external_identity_linked").count).to eq(1)
    end

    it "issues API tokens through the existing issuer on a first sign-in" do
      enable_api_tokens
      user
      google_tokens
      expect(response).to have_http_status(:created)
      expect(json["data"]).to include("access_token", "refresh_token", "session")
      expect(json.dig("data", "user", "id")).to eq(user.id)
      expect(ApiSession.where(user_id: user.id).count).to eq(1)
    end

    it "answers each account outcome explicitly, never with a session or tokens" do
      enable_api_tokens
      user
      google_session(email: "nobody@gmail.com")
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "details", 0)).to eq(
        "code" => "auth.no_account",
        "next_steps" => [ { "action" => "join_workspace", "available" => true, "requires" => "registration_link" },
                          { "action" => "create_workspace", "available" => false } ]
      )

      google_session(email_verified: false)
      expect(json.dig("error", "details", 0, "code")).to eq("google.email_unverified")

      link_google!(user, sub: "existing", email: "staff.person@gmail.com")
      google_tokens(sub: "another")
      expect(response).to have_http_status(:conflict)
      expect(json.dig("error", "details", 0, "code")).to eq("google.identity_conflict")
      expect(ApiSession.count).to eq(0)

      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    it "does not reveal anything for a bad token, whatever account the email would match" do
      user
      google_session(aud: "someone-else.apps.googleusercontent.com")
      expect(response).to have_http_status(:unauthorized)
      expect(json.dig("error", "details")).to eq([])
      expect(ExternalIdentity.count).to eq(0)
    end
  end

  describe "ordinary password login (deprecated)" do
    def password_login = post("/api/v1/auth/login", params: { login: user.email, password: password }, as: :json)

    def token_login
      post "/api/v1/auth/tokens", params: { login: user.email, password: password }, as: :json
    end

    context "while password_login is on (the default, for existing web and mobile clients)" do
      it "keeps /auth/login working and marks it deprecated" do
        password_login
        expect(response).to have_http_status(:ok)
        expect(response.headers["Deprecation"]).to eq("@#{Time.utc(2026, 12, 19).to_i}")
        expect(response.headers).not_to have_key("Sunset")
      end

      it "keeps /auth/tokens working, deprecated, and announces a configured sunset" do
        enable_api_tokens
        with_authentication_config(password_login_sunset: "2027-06-30")
        token_login
        expect(response).to have_http_status(:created)
        expect(response.headers["Deprecation"]).to be_present
        expect(response.headers["Sunset"]).to eq("Wed, 30 Jun 2027 00:00:00 GMT")
      end

      it "still refuses a wrong password with the same 401" do
        post "/api/v1/auth/login", params: { login: user.email, password: "wrong" }, as: :json
        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when password_login is switched off" do
      before do
        with_authentication_config(password_login: false)
        enable_api_tokens
      end

      it "refuses /auth/login and /auth/tokens with 403 before any credential is read" do
        expect_any_instance_of(User).not_to receive(:valid_password?)
        password_login
        expect(response).to have_http_status(:forbidden)
        expect(json.dig("error", "details", 0, "code")).to eq("auth.password_login_disabled")
        expect(json["message"]).to eq(I18n.t("sign_in_methods.errors.password_login_disabled"))

        token_login
        expect(response).to have_http_status(:forbidden)
        expect(json.dig("error", "details", 0, "code")).to eq("auth.password_login_disabled")
        expect(ApiSession.count).to eq(0)

        get "/api/v1/me", as: :json
        expect(response).to have_http_status(:unauthorized)
      end

      it "still counts refused attempts against the login rate limit" do
        original = Rails.cache
        Rails.cache = ActiveSupport::Cache::MemoryStore.new # the test env cache is a null store (no limits)
        11.times { password_login }
        expect(response).to have_http_status(:too_many_requests)
      ensure
        Rails.cache = original
      end

      it "keeps password confirmation of sensitive actions: Google link and unlink" do
        sign_in user # an existing session (Devise test helper), not the API password login
        post "/api/v1/auth/google/nonce", params: { purpose: "link" }, as: :json
        nonce = json.dig("data", "nonce")
        post "/api/v1/me/external_identities/google",
             params: { id_token: google_id_token(nonce: nonce, sub: "linked-sub", email: "staff.person@gmail.com"),
                       nonce: nonce, password: "wrong" }, as: :json
        expect(json.dig("error", "details", 0, "code")).to eq("google.password_invalid")

        post "/api/v1/auth/google/nonce", params: { purpose: "link" }, as: :json
        nonce = json.dig("data", "nonce")
        post "/api/v1/me/external_identities/google",
             params: { id_token: google_id_token(nonce: nonce, sub: "linked-sub", email: "staff.person@gmail.com"),
                       nonce: nonce, password: password }, as: :json
        expect(response).to have_http_status(:created)

        delete "/api/v1/me/external_identities/google", params: { password: password }, as: :json
        expect(response).to have_http_status(:ok)
      end

      it "keeps the existing session, refresh and logout of already signed-in clients" do
        sign_in user
        get "/api/v1/me", as: :json
        expect(response).to have_http_status(:ok)
        delete "/api/v1/auth/logout", as: :json
        expect(response).to have_http_status(:ok)
      end

      it "keeps Continue with Google working" do
        user
        google_session
        expect(response).to have_http_status(:ok)
      end
    end
  end
end
