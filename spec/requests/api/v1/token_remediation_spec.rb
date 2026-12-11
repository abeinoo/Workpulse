require "rails_helper"

# Audit remediation for API token authentication: M5 activation / readiness,
# M2 grace payload lifetime, token vs cookie precedence.
RSpec.describe "API token authentication — remediation", type: :request do
  let(:business) { create(:business) }
  let(:alice) { create(:user, business: business, email: "alice@example.com", password: "secret-pass-1", password_confirmation: "secret-pass-1") }
  let(:bob)   { create(:user, business: business, email: "bob@example.com", password: "secret-pass-1", password_confirmation: "secret-pass-1") }

  def json = JSON.parse(response.body)

  def tokens_for(user, install_id: SecureRandom.uuid)
    post "/api/v1/auth/tokens", params: { login: user.email, password: "secret-pass-1", device: { install_id: install_id } }, as: :json
    json["data"]
  end

  describe "explicit activation (M5)" do
    it "keeps every token endpoint inactive and refuses Bearer tokens when switched off, cookie login unaffected" do
      issued = tokens_for(alice)
      allow(OrganizationAccess::ApiTokens).to receive(:configured_on?).and_return(false)

      post "/api/v1/auth/tokens", params: { login: alice.email, password: "secret-pass-1" }, as: :json
      expect(response).to have_http_status(:not_found)
      post "/api/v1/auth/tokens/refresh", params: { refresh_token: issued["refresh_token"] }, as: :json
      expect(response).to have_http_status(:not_found)
      get "/api/v1/auth/sessions", headers: { "Authorization" => "Bearer #{issued['access_token']}" }
      expect(response).to have_http_status(:unauthorized)

      post "/api/v1/auth/login", params: { session: { login: alice.email, password: "secret-pass-1" } }, as: :json
      expect(response).to have_http_status(:ok)
    end

    it "is inactive without Active Record encryption keys, naming only the missing settings" do
      allow(ActiveRecord::Encryption.config).to receive(:key_derivation_salt)
        .and_raise(ActiveRecord::Encryption::Errors::Configuration, "Missing Active Record encryption credential")
      expect(OrganizationAccess::ApiTokens.enabled?).to be(false)
      expect(EncryptionReadiness.missing).to eq([ :key_derivation_salt ])
      post "/api/v1/auth/tokens", params: { login: alice.email, password: "secret-pass-1" }, as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "ships switched off outside test" do
      raw = YAML.load_file(Rails.root.join("config/api_tokens.yml"), aliases: true)
      expect(raw.dig("shared", "enabled")).to be(false)
      expect(raw.dig("production", "enabled")).to be_nil
    end
  end

  describe "grace payload lifetime (M2)" do
    it "serves the same pair inside 10 seconds, clears the payload when read after, and never revokes other devices" do
      other = tokens_for(alice, install_id: "other")
      first = tokens_for(alice, install_id: "this")
      post "/api/v1/auth/tokens/refresh", params: { refresh_token: first["refresh_token"] }, as: :json
      rotated = json["data"]
      used = ApiRefreshToken.find_by!(token_digest: OrganizationAccess::ApiTokens.digest(first["refresh_token"]))
      expect(used.reload.replay_payload).to be_present

      travel 9.seconds do
        post "/api/v1/auth/tokens/refresh", params: { refresh_token: first["refresh_token"] }, as: :json
        expect(json.dig("data", "refresh_token")).to eq(rotated["refresh_token"])
      end
      travel 11.seconds do
        post "/api/v1/auth/tokens/refresh", params: { refresh_token: first["refresh_token"] }, as: :json
        expect(response).to have_http_status(:unauthorized)
      end
      expect(used.reload.replay_payload).to be_nil
      get "/api/v1/auth/sessions", headers: { "Authorization" => "Bearer #{other['access_token']}" }
      expect(response).to have_http_status(:ok)
    end

    it "is swept every minute once the window has passed (idempotent)" do
      first = tokens_for(alice)
      post "/api/v1/auth/tokens/refresh", params: { refresh_token: first["refresh_token"] }, as: :json
      expect(ApiRefreshToken.where.not(replay_payload: nil).count).to eq(1)
      OrganizationAccess::ApiTokenReplaySweepJob.perform_now(now: 5.seconds.from_now)
      expect(ApiRefreshToken.where.not(replay_payload: nil).count).to eq(1)
      2.times { OrganizationAccess::ApiTokenReplaySweepJob.perform_now(now: 11.seconds.from_now) }
      expect(ApiRefreshToken.where.not(replay_payload: nil).count).to eq(0)
    end

    it "runs the sweep every minute" do
      entry = YAML.load_file(Rails.root.join("config/recurring.yml")).dig("production", "api_token_replay_sweep")
      expect(entry).to include("class" => "OrganizationAccess::ApiTokenReplaySweepJob", "schedule" => "every minute")
    end
  end

  describe "token and cookie precedence" do
    it "authenticates as the token's user when another user's cookie is present" do
      token = tokens_for(alice)["access_token"]
      sign_in bob
      get "/api/v1/auth/sessions", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:ok)
      expect(json["data"].map { |s| s["current"] }).to eq([ true ])
      expect(ApiSession.find_by!(public_id: json["data"].first["id"]).user).to eq(alice)
    end

    it "never falls back to the cookie when the token is invalid" do
      sign_in bob
      get "/api/v1/auth/sessions", headers: { "Authorization" => "Bearer wpa_not-a-real-token" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "keeps the cookie path when no token is sent" do
      sign_in bob
      get "/api/v1/auth/sessions"
      expect(response).to have_http_status(:ok)
    end
  end
end
