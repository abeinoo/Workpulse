require "rails_helper"

# POST /api/v1/auth/email_otp… (docs/architecture/authentication_modernization.md §4, §7).
RSpec.describe "Email one-time-code sign-in API", type: :request do
  include ActiveJob::TestHelper

  let(:business) { create(:business) }
  let(:password) { "secret-pass-1" }
  let(:email) { "staff.person@example.com" }
  let!(:user) do
    create(:user, business: business, email: email, password: password, password_confirmation: password)
      .tap { |u| u.update_column(:email_status, "legacy") }
  end

  def json = JSON.parse(response.body)

  def request_code(address = email, headers: {})
    perform_enqueued_jobs { post "/api/v1/auth/email_otp", params: { email: address }, headers: headers, as: :json }
  end

  def challenge_token = json.dig("data", "challenge_token")

  def verify_session(token, code, headers: {})
    post "/api/v1/auth/email_otp/session", params: { challenge_token: token, otp_code: code }, headers: headers, as: :json
  end

  def verify_tokens(token, code)
    post "/api/v1/auth/email_otp/tokens",
         params: { challenge_token: token, otp_code: code,
                   device: { name: "Pixel", platform: "android", install_id: SecureRandom.uuid } }, as: :json
  end

  def password_login
    post "/api/v1/auth/login", params: { login: email, password: password }, as: :json
  end

  def enable_api_tokens = allow(OrganizationAccess::ApiTokens).to receive(:enabled?).and_return(true)

  describe "existing active account" do
    it "signs in to the cookie session with the same payload as the password login" do
      password_login
      expected = json["data"]
      delete "/api/v1/auth/logout", as: :json

      request_code
      expect(response).to have_http_status(:accepted)
      expect(json["data"].keys).to contain_exactly("challenge_token", "channel", "delivery_channel", "delivery_state",
                                                   "destination_hint", "expires_at", "resend_available_at",
                                                   "resends_remaining")
      code = otp_code_sent_to(email)
      expect(response.body).not_to include(code)
      expect(response.headers["Cache-Control"]).to include("no-store")

      verify_session(challenge_token, code)
      expect(response).to have_http_status(:ok)
      expect(json.dig("data", "user")).to eq(expected)
      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:ok)
      delete "/api/v1/auth/logout", as: :json
      expect(response).to have_http_status(:ok)
    end

    it "issues API tokens through the existing issuer, refreshable as usual" do
      enable_api_tokens
      request_code
      verify_tokens(challenge_token, otp_code_sent_to(email))
      expect(response).to have_http_status(:created)
      expect(json["data"]).to include("access_token", "refresh_token", "access_token_expires_at", "session")
      expect(json.dig("data", "user", "id")).to eq(user.id)

      post "/api/v1/auth/tokens/refresh", params: { refresh_token: json.dig("data", "refresh_token") }, as: :json
      expect(response).to have_http_status(:ok)
    end

    it "keeps the browser login-CSRF rule of /auth/login" do
      original = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      request_code
      verify_session(challenge_token, otp_code_sent_to(email), headers: { "Origin" => "https://evil.example" })
      expect(response).to have_http_status(:forbidden)
      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:unauthorized)
    ensure
      ActionController::Base.allow_forgery_protection = original
    end
  end

  describe "no enumeration before verification" do
    it "answers a known and an unknown address with the same status and shape" do
      request_code
      known = [ response.status, json["data"].keys.sort, json.dig("data", "channel"), json.dig("data", "resends_remaining") ]
      request_code("nobody.here@example.com")
      expect([ response.status, json["data"].keys.sort, json.dig("data", "channel"), json.dig("data", "resends_remaining") ])
        .to eq(known)
    end

    it "refuses an invalid address with an account-independent 422" do
      request_code("not-an-email")
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "details", 0, "code")).to eq("otp.invalid_destination")
    end
  end

  describe "verified address without an eligible account" do
    it "answers no_account with onboarding next steps, issuing nothing and creating nothing" do
      enable_api_tokens
      request_code("nobody.here@example.com")
      expect { verify_tokens(challenge_token, otp_code_sent_to("nobody.here@example.com")) }
        .not_to change { [ User.count, Business.count, ApiSession.count, RegistrationRequest.count ] }
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "details", 0)).to eq(
        "code" => "auth.no_account",
        "next_steps" => [ { "action" => "join_workspace", "available" => true, "requires" => "registration_link" },
                          { "action" => "create_workspace", "available" => false } ]
      )
      expect(json.dig("data")).to be_nil
    end

    it "answers an inactive and a pending account explicitly, without a session" do
      user.update!(active: false)
      request_code
      verify_session(challenge_token, otp_code_sent_to(email))
      expect(json.dig("error", "details", 0, "code")).to eq("auth.account_inactive")

      user.update!(active: true)
      user.update_column(:encrypted_password, "")
      request_code
      verify_session(challenge_token, otp_code_sent_to(email))
      expect(json.dig("error", "details", 0)).to include("code" => "auth.account_pending_activation")
      expect(json.dig("error", "details", 0, "next_steps")).to eq([ { "action" => "activate_account", "available" => false } ])
      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:unauthorized)
    end

    it "never offers self-service activation (retired 2026-12-27: invitation only), even with the old switch on, and never renders the account" do
      enable_otp_flow(business, :account_activation)
      user.update_column(:encrypted_password, "")
      request_code
      verify_session(challenge_token, otp_code_sent_to(email))
      expect(json.dig("error", "details", 0, "next_steps")).to eq([ { "action" => "activate_account", "available" => false } ])
      expect(response.body).not_to include(user.first_name, user.business.name, "\"id\":#{user.id}")
    end
  end

  describe "code errors" do
    it "refuses an invalid code, a replayed code and a forged challenge token" do
      request_code
      token = challenge_token
      code = otp_code_sent_to(email)
      verify_session(token, code == "000000" ? "111111" : "000000")
      expect(json.dig("error", "details", 0, "code")).to eq("otp.invalid")

      verify_session(token, code)
      expect(response).to have_http_status(:ok)
      delete "/api/v1/auth/logout", as: :json
      verify_session(token, code)
      expect(response).to have_http_status(:unprocessable_content)
      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:unauthorized)

      verify_session("forged", code)
      expect(json.dig("error", "details", 0, "code")).to eq("otp.not_found")
    end

    it "refuses a challenge token of another flow (purpose-scoped tokens)" do
      activation_token = OrganizationAccess::Identity::ChallengeToken.generate(SecureRandom.uuid, purpose: "account_activation")
      verify_session(activation_token, "123456")
      expect(json.dig("error", "details", 0, "code")).to eq("otp.not_found")
    end

    it "answers a resend before the cooldown with 429 and Retry-After" do
      request_code
      post "/api/v1/auth/email_otp/resend", params: { challenge_token: challenge_token }, as: :json
      expect(response).to have_http_status(:too_many_requests)
      expect(json.dig("error", "details", 0, "code")).to eq("otp.cooldown")
      expect(response.headers["Retry-After"].to_i).to be_between(1, 60)
    end
  end

  describe "rate limiting" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new # the test env cache is a null store (no limits)
      example.run
    ensure
      Rails.cache = original
    end

    it "limits starts per IP and mailbox, across case, +tag and Gmail-dot variants" do
      variants = %w[mona.adel@gmail.com Mona.Adel@gmail.com monaadel@gmail.com mona.adel+a@gmail.com m.o.n.a.adel@googlemail.com]
      variants.each { |address| request_code(address) }
      expect(response).to have_http_status(:accepted)
      request_code("mona.adel+b@gmail.com")
      expect(response).to have_http_status(:too_many_requests)
      request_code # another mailbox from the same IP is unaffected
      expect(response).to have_http_status(:accepted)
    end

    it "limits starts per mailbox from any IP" do
      10.times do |i|
        perform_enqueued_jobs do
          post "/api/v1/auth/email_otp", params: { email: email }, headers: { "REMOTE_ADDR" => "10.0.0.#{i + 1}" }, as: :json
        end
      end
      post "/api/v1/auth/email_otp", params: { email: email }, headers: { "REMOTE_ADDR" => "10.0.1.1" }, as: :json
      expect(response).to have_http_status(:too_many_requests)
    end

    it "limits verification steps per IP" do
      30.times { verify_session("forged", "123456") }
      verify_session("forged", "123456")
      expect(response).to have_http_status(:too_many_requests)
    end

    it "keeps cache keys free of the address" do
      request_code
      keys = Rails.cache.instance_variable_get(:@data).keys
      expect(keys.join).not_to include(email)
    end
  end

  describe "availability" do
    it "answers 404 on every endpoint while email sign-in is off" do
      allow(OrganizationAccess::Identity::SignInMethods).to receive(:email_otp_enabled?).and_return(false)
      %w[/api/v1/auth/email_otp /api/v1/auth/email_otp/resend /api/v1/auth/email_otp/session /api/v1/auth/email_otp/tokens]
        .each do |path|
          post path, params: { email: email }, as: :json
          expect(response).to have_http_status(:not_found)
        end
    end

    it "is off without a live email channel or without the switch" do
      allow(Messaging).to receive(:live?).and_call_original
      allow(Messaging).to receive(:live?).with("email").and_return(false)
      expect(OrganizationAccess::Identity::SignInMethods.email_otp_enabled?).to be(false)
    end

    it "answers 404 on the tokens endpoint while API tokens are off" do
      allow(OrganizationAccess::ApiTokens).to receive(:enabled?).and_return(false)
      request_code
      verify_tokens(challenge_token, otp_code_sent_to(email))
      expect(response).to have_http_status(:not_found)
    end

    it "answers 422 otp.channel_unavailable (no other channel) when email delivery is down" do
      allow(Messaging).to receive(:available?).and_call_original
      allow(Messaging).to receive(:available?).with("email").and_return(false)
      request_code
      expect(response).to have_http_status(:unprocessable_content)
      expect(json.dig("error", "details", 0, "code")).to eq("otp.channel_unavailable")
    end
  end

  describe "logging" do
    it "filters the address, code and challenge token from request logs" do
      filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      filtered = filter.filter("email" => email, "otp_code" => "123456", "challenge_token" => "abc")
      expect(filtered.values).to all(eq("[FILTERED]"))
    end

    it "never writes the code or the address to the application log" do
      logged = []
      allow(Rails.logger).to receive(:info).and_wrap_original { |original, *args| logged << args.join; original.call(*args) }
      request_code
      code = otp_code_sent_to(email)
      verify_session(challenge_token, code)
      expect(logged.join).not_to include(code)
      expect(logged.join).not_to include(email)
    end
  end
end
