require "rails_helper"

# API token authentication (PR #223; T-1…T-7).
RSpec.describe "API token authentication", type: :request do
  let(:business) { create(:business) }
  let(:user) { create(:user, business: business, email: "staff@example.com", password: "secret-pass-1", password_confirmation: "secret-pass-1") }

  def json = JSON.parse(response.body)

  def sign_in_tokens(install_id: SecureRandom.uuid, as: user, password: "secret-pass-1")
    post "/api/v1/auth/tokens", params: { login: as.email, password: password,
                                          device: { name: "Front desk", platform: "ios", app_version: "1.2.0", install_id: install_id } }, as: :json
    json["data"]
  end

  def auth(token) = { "Authorization" => "Bearer #{token}" }

  def me_status(token)
    get "/api/v1/auth/sessions", headers: auth(token)
    response.status
  end

  describe "sign-in (T-1)" do
    it "issues an access and a refresh token with the login payload, no cookie, no-store" do
      data = sign_in_tokens
      expect(response).to have_http_status(:created)
      expect(data["access_token"]).to start_with("wpa_")
      expect(data["refresh_token"]).to start_with("wpr_")
      expect(Time.zone.parse(data["access_token_expires_at"])).to be_within(5.seconds).of(15.minutes.from_now)
      expect(Time.zone.parse(data["refresh_token_expires_at"])).to be_within(5.seconds).of(30.days.from_now)
      expect(data["user"]["id"]).to eq(user.id)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(response.headers["Set-Cookie"].to_s).not_to include("_session")
      expect(ApiSession.last).to have_attributes(user: user, business: business, device_platform: "ios")
      expect(ApiAccessToken.last.token_digest).not_to eq(data["access_token"])
    end

    it "answers bad credentials with one opaque 401 and audits nothing" do
      post "/api/v1/auth/tokens", params: { login: user.email, password: "wrong" }, as: :json
      expect(response).to have_http_status(:unauthorized)
      post "/api/v1/auth/tokens", params: { login: "nobody@example.com", password: "wrong" }, as: :json
      expect(response).to have_http_status(:unauthorized)
      expect(ApiSession.count).to eq(0)
    end
  end

  describe "use" do
    it "authenticates API requests with the access token" do
      expect(me_status(sign_in_tokens["access_token"])).to eq(200)
      expect(json["data"].first["current"]).to be(true)
    end

    it "refuses an expired access token (15 minutes)" do
      token = sign_in_tokens["access_token"]
      travel 16.minutes do
        expect(me_status(token)).to eq(401)
      end
    end

    it "refuses after the session's idle (30 days) or absolute (90 days) expiry" do
      session = ApiSession.find_by!(public_id: sign_in_tokens["session"]["id"])
      token = OrganizationAccess::ApiTokens::TokenPair.create!(session, generation: 99).access_token
      session.update_columns(idle_expires_at: 1.minute.ago)
      expect(me_status(token)).to eq(401)
      session.update_columns(idle_expires_at: 1.day.from_now, absolute_expires_at: 1.minute.ago)
      expect(me_status(token)).to eq(401)
    end

    it "refuses a refresh token, an unknown token and a device token used as access tokens" do
      data = sign_in_tokens
      expect(me_status(data["refresh_token"])).to eq(401)
      expect(me_status("wpa_#{SecureRandom.urlsafe_base64(32)}")).to eq(401)
      expect(me_status("plain-device-token")).to eq(401)
    end

    it "never falls back to the cookie session when a Bearer token is invalid" do
      sign_in user
      get "/api/v1/auth/sessions"
      expect(response).to have_http_status(:ok)
      get "/api/v1/auth/sessions", headers: auth("wpa_invalid")
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["WWW-Authenticate"]).to include("invalid_token")
    end

    it "ignores tokens on web pages" do
      token = sign_in_tokens["access_token"]
      get root_path, headers: auth(token)
      expect(response).to redirect_to(new_user_session_path)
    end

    it "keeps the cookie login working unchanged (T-7)" do
      post "/api/v1/auth/login", params: { session: { login: user.email, password: "secret-pass-1" } }, as: :json
      expect(response).to have_http_status(:ok)
      get "/api/v1/auth/sessions"
      expect(response).to have_http_status(:ok)
    end

    it "logs the session public id and realm but never the token" do
      data = sign_in_tokens
      io = StringIO.new
      original = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(io)
      get "/api/v1/auth/sessions", headers: auth(data["access_token"])
      Rails.logger = original
      expect(io.string).to include(data["session"]["id"], '"auth_realm":"token"')
      expect(io.string).not_to include(data["access_token"])
    end
  end

  describe "rotation (T-2)" do
    it "rotates: the old refresh token is used, a new pair works" do
      data = sign_in_tokens
      post "/api/v1/auth/tokens/refresh", params: { refresh_token: data["refresh_token"] }, as: :json
      expect(response).to have_http_status(:ok)
      fresh = json["data"]
      expect(fresh["refresh_token"]).not_to eq(data["refresh_token"])
      expect(me_status(fresh["access_token"])).to eq(200)
      expect(ApiRefreshToken.order(:generation).last.generation).to eq(2)
    end

    it "returns the same previous result for a retry within 10 seconds" do
      data = sign_in_tokens
      post "/api/v1/auth/tokens/refresh", params: { refresh_token: data["refresh_token"] }, as: :json
      first = json["data"]
      travel 5.seconds do
        post "/api/v1/auth/tokens/refresh", params: { refresh_token: data["refresh_token"] }, as: :json
        expect(response).to have_http_status(:ok)
        expect(json["data"].slice("access_token", "refresh_token")).to eq(first.slice("access_token", "refresh_token"))
        expect(me_status(first["access_token"])).to eq(200)
      end
    end

    it "revokes only that device's session on reuse after the grace period, with a durable audit entry" do
      other_device = sign_in_tokens(install_id: "other")
      data = sign_in_tokens
      post "/api/v1/auth/tokens/refresh", params: { refresh_token: data["refresh_token"] }, as: :json
      fresh = json["data"]
      travel 11.seconds do
        post "/api/v1/auth/tokens/refresh", params: { refresh_token: data["refresh_token"] }, as: :json
        expect(response).to have_http_status(:unauthorized)
        expect(me_status(fresh["access_token"])).to eq(401)
        expect(me_status(other_device["access_token"])).to eq(200)
      end
      session = ApiSession.find_by!(public_id: data["session"]["id"])
      expect(session.revoked_reason).to eq("refresh_reuse")
      expect(AuditLog.find_by(action: "api_session_refresh_reuse", auditable: session)).to be_present
    end

    it "clears the grace replay payload on the next rotation" do
      data = sign_in_tokens
      post "/api/v1/auth/tokens/refresh", params: { refresh_token: data["refresh_token"] }, as: :json
      second = json["data"]["refresh_token"]
      post "/api/v1/auth/tokens/refresh", params: { refresh_token: second }, as: :json
      expect(ApiRefreshToken.where.not(replay_payload: nil).count).to eq(1)
    end
  end

  describe "session limit (T-3)" do
    it "keeps at most 10 live sessions, revoking the least recently used on the 11th sign-in" do
      tokens = Array.new(10) { |i| travel(i.minutes) { sign_in_tokens(install_id: "install-#{i}")["access_token"] } }
      oldest = ApiSession.order(:created_at).first
      travel(20.minutes) { sign_in_tokens(install_id: "install-11") }
      expect(ApiSession.live.where(user: user).count).to eq(10)
      expect(oldest.reload.revoked_reason).to eq("session_limit")
      expect(me_status(tokens.first)).to eq(401)
    end

    it "replaces the previous session of the same install" do
      first = sign_in_tokens(install_id: "phone-1")
      sign_in_tokens(install_id: "phone-1")
      expect(ApiSession.find_by!(public_id: first["session"]["id"]).revoked_reason).to eq("replaced_by_login")
      expect(ApiSession.live.where(user: user).count).to eq(1)
    end
  end

  describe "logout and my devices" do
    it "logs out this device" do
      data = sign_in_tokens
      delete "/api/v1/auth/tokens/current", headers: auth(data["access_token"])
      expect(response).to have_http_status(:ok)
      expect(me_status(data["access_token"])).to eq(401)
    end

    it "revokes one of my sessions, never another user's (404)" do
      mine = sign_in_tokens(install_id: "a")
      other_user = create(:user, business: business, email: "other@example.com", password: "secret-pass-1", password_confirmation: "secret-pass-1")
      theirs = sign_in_tokens(install_id: "b", as: other_user)
      delete "/api/v1/auth/sessions/#{theirs['session']['id']}", headers: auth(mine["access_token"])
      expect(response).to have_http_status(:not_found)
      expect(me_status(theirs["access_token"])).to eq(200)
    end

    it "revokes all my sessions" do
      a = sign_in_tokens(install_id: "a")
      b = sign_in_tokens(install_id: "b")
      delete "/api/v1/auth/sessions", headers: auth(a["access_token"])
      expect(json["data"]["revoked"]).to eq(2)
      expect(me_status(b["access_token"])).to eq(401)
    end
  end

  describe "account changes (§8, T-4)" do
    it "ends every session when the password changes, by either path" do
      data = sign_in_tokens
      user.reload.update!(password: "another-pass-2", password_confirmation: "another-pass-2")
      expect(me_status(data["access_token"])).to eq(401)
      expect(ApiSession.find_by!(public_id: data["session"]["id"]).revoked_reason).to eq("password_changed")
    end

    it "records the administrator who reset the password" do
      data = sign_in_tokens
      admin = create(:user, :owner, business: business)
      sign_in admin
      patch admin_user_password_path(user), params: { user: { password: "reset-pass-3", password_confirmation: "reset-pass-3" } }
      session = ApiSession.find_by!(public_id: data["session"]["id"])
      expect(session).to have_attributes(revoked_reason: "password_changed", revoked_by: admin)
      expect(AuditLog.find_by(action: "api_sessions_revoked_all").actor).to eq(admin)
    end

    it "ends every session on deactivation" do
      data = sign_in_tokens
      owner = create(:user, :owner, business: business)
      OrganizationAccess::Accounts.toggle_active!(actor: owner, user: user.reload)
      expect(me_status(data["access_token"])).to eq(401)
      expect(ApiSession.find_by!(public_id: data["session"]["id"])).to have_attributes(revoked_reason: "deactivated", revoked_by: owner)
    end

    it "refuses a token whose session fingerprint no longer matches (password changed outside the model hooks)" do
      data = sign_in_tokens
      user.update_column(:encrypted_password, Devise::Encryptor.digest(User, "changed-elsewhere"))
      expect(me_status(data["access_token"])).to eq(401)
    end
  end

  it "keeps tokens out of the request log params" do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    filtered = filter.filter("access_token" => "wpa_x", "refresh_token" => "wpr_x", "install_id" => "abc", "password" => "p")
    expect(filtered.values.uniq).to eq([ "[FILTERED]" ])
  end
end
