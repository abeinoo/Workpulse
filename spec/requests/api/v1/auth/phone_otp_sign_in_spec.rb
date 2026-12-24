require "rails_helper"

# /api/v1/auth/phone_otp… (docs/architecture/phone_otp_sign_in.md §4–§7, §9).
RSpec.describe "Phone one-time-code sign-in API", type: :request do
  include ActiveJob::TestHelper

  let(:number) { "+201012345678" }
  let(:business) { create(:business, phone_country: "EG", default_locale: "en") }
  let!(:user) { phone_user!(number, status: "verified", business: business, preferred_locale: "en") }

  before { create_phone_switch!(enabled: true) }

  def data = response.parsed_body["data"]
  def error_code = response.parsed_body.dig("error", "details", 0, "code")
  def enable_api_tokens = allow(OrganizationAccess::ApiTokens).to receive(:enabled?).and_return(true)

  def expect_otp_refusal(code)
    expect(response).to have_http_status(:unprocessable_content)
    expect(error_code).to eq(code)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(ApiSession.count).to eq(0)
  end

  describe "starting" do
    it "answers a masked challenge and sends the code by WhatsApp" do
      _, code = request_phone_code(number)

      expect(response).to have_http_status(:accepted)
      expect(data.keys).to contain_exactly("challenge_token", "channel", "delivery_channel", "delivery_state",
                                           "destination_hint", "expires_at", "resend_available_at", "resends_remaining")
      expect(data).to include("channel" => "whatsapp", "delivery_channel" => "whatsapp", "delivery_state" => "queued",
                              "destination_hint" => "••••••78", "resends_remaining" => 3)
      expect(code).to match(/\A\d{6}\z/)
      expect(response.body).not_to include(code)
      expect(response.body).not_to include(number)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect_no_html_cookies
    end

    it "sends by SMS when asked, and refuses another channel" do
      request_phone_code(number, channel: "sms")
      expect(Messaging::Adapters::Fake.last_to(number).channel).to eq("sms")

      request_phone_code(number, channel: "email")
      expect_otp_refusal("otp.invalid_channel")
    end

    it "accepts only a complete E.164 number, before any account query" do
      [ "01012345678", "00201012345678", "+20 101 234 5678", "+٢٠١٠١٢٣٤٥٦٧٨", "+0201012345678", "+12345", "x", "a@b.co" ].each do |value|
        expect(OrganizationAccess::Identity::PhoneSignInAccounts).not_to receive(:eligible_for)
        request_phone_code(value)
        expect_otp_refusal("otp.invalid_destination")
      end
    end

    it "trims surrounding whitespace, and answers 400 without a number" do
      request_phone_code(" #{number} ")
      expect(response).to have_http_status(:accepted)
      expect(otp_code_sent_to(number)).to be_present

      post "/api/v1/auth/phone_otp", params: {}, as: :json
      expect(response).to have_http_status(:bad_request)
    end

    it "never shows a WhatsApp failure or the SMS fallback" do
      Messaging::Adapters::Fake.fail_next!(1, retryable: false, failure_kind: :recipient, error_code: "not_on_whatsapp")
      perform_enqueued_jobs { post "/api/v1/auth/phone_otp", params: { phone: number }, as: :json }

      expect(Messaging::Adapters::Fake.last_to(number).channel).to eq("sms")
      expect(data).to include("channel" => "whatsapp", "delivery_channel" => "whatsapp", "delivery_state" => "queued")
      travel 61.seconds
      perform_enqueued_jobs { post "/api/v1/auth/phone_otp/resend", params: { challenge_token: data["challenge_token"] }, as: :json }
      expect(response).to have_http_status(:accepted)
      expect(data).to include("delivery_channel" => "whatsapp", "delivery_state" => "queued", "resends_remaining" => 2)
    end
  end

  describe "signing in to the browser session" do
    it "returns the login payload and a CSRF token, and sets only the phone cookie" do
      token, code = request_phone_code(number)
      verify_phone_session(token, code)

      expect(response).to have_http_status(:ok)
      expect(data.keys).to contain_exactly("user", "csrf_token")
      expect(data["user"]).to include("id" => user.id, "phone_number" => number, "business_id" => business.id)
      expect(set_cookie_lines.size).to eq(1)
      expect(set_cookie_lines.first).to match(/\Awp_phone_session=wpc_[\w-]+; path=\/; httponly; samesite=strict\z/i)
      expect(response.headers["Cache-Control"]).to include("no-store")

      get "/api/v1/me", as: :json
      expect(data.dig("user", "id")).to eq(user.id)
      expect(data["session"]).to include("realm" => "api_cookie", "api_session_id" => ApiSession.last.public_id)
    end

    it "gives the same user payload as the password login" do
      user.update!(password: "secret-pass-1", password_confirmation: "secret-pass-1")
      post "/api/v1/auth/login", params: { login: number, password: "secret-pass-1" }, as: :json
      expected = data
      delete "/api/v1/auth/logout", as: :json

      phone_sign_in!(user)
      expect(data["user"]).to eq(expected)
    end

    it "stores the challenge's generations, a 30/90-day lifetime and no refresh token, and audits the session" do
      phone_sign_in!(user)
      session = ApiSession.last

      expect(session).to have_attributes(user_id: user.id, business_id: business.id, transport: "cookie",
                                         sign_in_method: "phone_otp", device_platform: "web",
                                         feature_generation: phone_switch["generation"], business_generation: 1, user_generation: 1)
      expect(session.idle_expires_at).to be_within(5.seconds).of(30.days.from_now)
      expect(session.absolute_expires_at).to be_within(5.seconds).of(90.days.from_now)
      expect(session.refresh_tokens).to be_empty
      expect(session.access_tokens.sole.expires_at).to eq(session.absolute_expires_at)
      entry = AuditLog.where(action: "api_session_created", auditable_id: session.id).sole
      expect(entry.metadata).to include("method" => "phone_otp", "realm" => "api_cookie")
    end

    it "marks a legacy number verified on sign-in (§2.12 point 6), and leaves a verified one as it was" do
      user.update_columns(phone_number_status: "legacy", phone_number_verified_at: nil)
      phone_sign_in!(user)
      expect(user.reload).to have_attributes(phone_number_status: "verified", phone_number_verified_at: be_present)
      expect { phone_sign_in!(user) }.not_to(change { user.reload.attributes.slice("phone_number_status", "phone_number_verified_at") })
    end

    it "replaces the phone session this browser already had" do
      phone_sign_in!(user)
      first = ApiSession.last
      travel 1.minute
      csrf = phone_sign_in!(user)

      expect(first.reload.revoked_reason).to eq("replaced_by_login")
      expect(AuditLog.where(action: "api_session_revoked", auditable_id: first.id).sole.metadata["reason"]).to eq("replaced_by_login")
      get "/api/v1/auth/phone_otp/csrf", as: :json
      expect(data["csrf_token"]).to eq(csrf)
    end
  end

  describe "signing in to API tokens" do
    before { enable_api_tokens }

    it "answers the token body and works, without an Origin, for a native client" do
      token, code = request_phone_code(number, headers: {})
      verify_phone_tokens(token, code)

      expect(response).to have_http_status(:created)
      expect(data.keys).to contain_exactly("access_token", "access_token_expires_at", "refresh_token",
                                           "refresh_token_expires_at", "session", "user")
      expect(set_cookie_lines).to be_empty
      expect(ApiSession.last).to have_attributes(transport: "bearer", sign_in_method: "phone_otp", device_platform: "ios")

      bearer = { "Authorization" => "Bearer #{data['access_token']}" }
      refresh = data["refresh_token"]
      get "/api/v1/me", headers: bearer, as: :json
      expect(data["session"]).to include("realm" => "token")
      post "/api/v1/auth/tokens/refresh", params: { refresh_token: refresh }, as: :json
      expect(response).to have_http_status(:ok)
    end

    it "answers 404 while API tokens are off, without using the code" do
      token, code = request_phone_code(number)
      allow(OrganizationAccess::ApiTokens).to receive(:enabled?).and_return(false)
      verify_phone_tokens(token, code)
      expect(response).to have_http_status(:not_found)
      expect(Verification::Challenge.last).to have_attributes(status: "pending", attempts_count: 0)
    end
  end

  describe "refusals" do
    it "answers wrong, expired, locked and ended codes without an account outcome" do
      token, code = request_phone_code(number)
      wrong = code == "000000" ? "111111" : "000000"
      verify_phone_session(token, wrong)
      expect_otp_refusal("otp.invalid")

      travel 11.minutes # the WhatsApp code's own validity
      verify_phone_session(token, code)
      expect_otp_refusal("otp.invalid")
      3.times { verify_phone_session(token, wrong) }
      expect_otp_refusal("otp.locked")

      token, code = request_phone_code(number)
      travel 29.minutes + 59.seconds
      verify_phone_session(token, wrong)
      expect_otp_refusal("otp.invalid")
      travel 1.second
      verify_phone_session(token, code)
      expect(error_code).to be_in(%w[otp.expired otp.not_found])
      expect(ApiSession.count).to eq(0)
    end

    it "uses a code once" do
      token, code = request_phone_code(number)
      verify_phone_session(token, code)
      cookies.delete(phone_cookie_name)
      verify_phone_session(token, code)
      expect(error_code).to eq("otp.invalid")
      expect(ApiSession.count).to eq(1)
    end

    it "never signs in with a decoy, whatever the code" do
      allow(Messaging).to receive(:deliverable?).and_return(false) # §2.12: only an undeliverable number gets a decoy
      token, code = request_phone_code("+201055555555")
      expect(code).to be_nil
      4.times do
        verify_phone_session(token, "123456")
        expect_otp_refusal("otp.invalid")
      end
      verify_phone_session(token, "123456")
      expect_otp_refusal("otp.locked")
    end

    it "keeps email and phone challenges apart" do
      token, code = request_phone_code(number)
      stub_const("OrganizationAccess::Identity::SignInMethods", Module.new { def self.email_otp_enabled? = true })
      post "/api/v1/auth/email_otp/session", params: { challenge_token: token, otp_code: code }, as: :json
      expect(error_code).to eq("otp.not_found")

      other = OrganizationAccess::Identity::ChallengeToken.generate(Verification::Challenge.last.public_id, purpose: "sign_in")
      verify_phone_session(other, code)
      expect_otp_refusal("otp.not_found")
    end
  end

  # Owner decision 2026-12-22 (§2.12, §4.5): the phone is proven first; only then
  # is the account outcome answered, with the email sign-in contract.
  describe "after a valid code" do
    let(:unknown) { "+201099990078" }

    def phone_cookie_set? = Array(response.headers["Set-Cookie"]).join("\n").include?("#{phone_cookie_name}=") &&
                            !Array(response.headers["Set-Cookie"]).join("\n").include?("#{phone_cookie_name}=;")

    it "answers no_account with the join / create next steps for a number nobody holds, issuing and creating nothing" do
      token, code = request_phone_code(unknown)
      expect(code).to match(/\A\d{6}\z/)
      expect(phone_cookie_set?).to be(false) # nothing before the code
      expect { verify_phone_session(token, code) }
        .not_to change { [ User.count, Business.count, ApiSession.count, RegistrationRequest.count ] }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "details", 0)).to eq(
        "code" => "auth.no_account",
        "next_steps" => [ { "action" => "join_workspace", "available" => true, "requires" => "registration_link" },
                          { "action" => "create_workspace", "available" => false } ]
      )
      expect(response.parsed_body["data"]).to be_nil
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(phone_cookie_set?).to be(false)
      expect_no_html_cookies
      verify_phone_session(token, code)
      expect(error_code).to eq("otp.invalid") # single use
    end

    it "answers no_account on the tokens endpoint too" do
      enable_api_tokens
      token, code = request_phone_code(unknown)
      verify_phone_tokens(token, code)
      expect(error_code).to eq("auth.no_account")
      expect(ApiSession.count).to eq(0)
    end

    it "signs in an account whose number was unverified, and makes it verified" do
      user.update_columns(phone_number_status: "unverified", phone_number_verified_at: nil)
      token, code = request_phone_code(number)
      verify_phone_session(token, code)
      expect(response).to have_http_status(:ok)
      expect(user.reload).to have_attributes(phone_number_status: "verified", phone_number_verified_at: be_present)
      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:ok)
    end

    it "answers an inactive and a pending account explicitly, without a session" do
      user.update_columns(active: false)
      verify_phone_session(*request_phone_code(number))
      expect(error_code).to eq("auth.account_inactive")
      user.update_columns(active: true, encrypted_password: "")
      verify_phone_session(*request_phone_code(number))
      expect(error_code).to eq("auth.account_pending_activation")
      expect(response.parsed_body.dig("error", "details", 0, "next_steps").map { |step| step["action"] }).to eq([ "activate_account" ])
      expect(ApiSession.count).to eq(0)
    end

    it "answers a wrong code the same way for every number, before anything about an account" do
      [ number, unknown ].each do |value|
        token, = request_phone_code(value)
        verify_phone_session(token, "000000")
        expect_otp_refusal("otp.invalid")
      end
    end
  end

  describe "availability" do
    it "answers 404 everywhere but logout while phone sign-in is offered nowhere" do
      set_phone_switch!(false)
      requests = [ [ :post, "" ], [ :post, "/resend" ], [ :post, "/session" ], [ :post, "/tokens" ], [ :get, "/csrf" ] ]
      requests.each do |verb, path|
        public_send(verb, "/api/v1/auth/phone_otp#{path}", headers: phone_browser_headers, as: :json)
        expect(response).to have_http_status(:not_found), path
        expect(response.headers["Cache-Control"]).to include("no-store")
      end
      delete "/api/v1/auth/phone_otp/session", headers: phone_browser_headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(data).to eq("ended" => nil)
    end

    it "is not offered while the switch is off, even with a business override on, and sends no code (D4)" do
      set_phone_switch!(false)
      other = create(:business, phone_country: "EG")
      phone_user!("+201099999999", status: "verified", business: other)
      enable_otp_flow(other, :phone_sign_in)

      [ number, "+201099999999" ].each do |phone|
        _token, code = request_phone_code(phone)
        expect(response).to have_http_status(:not_found)
        expect(code).to be_nil
      end
      expect(Messaging::Adapters::Fake.inbox).to be_empty
      expect(Verification::Challenge.count).to eq(0)
    end

    it "with the switch on, keeps out only the business whose override is off (D4)" do
      set_phone_switch!(true)
      other = create(:business, phone_country: "EG")
      phone_user!("+201099999999", status: "verified", business: other)
      other.assign_otp_flow_override("phone_sign_in", false)
      other.save!

      token, code = request_phone_code("+201099999999") # §2.12: a real code, then the outcome
      expect(response).to have_http_status(:accepted)
      verify_phone_session(token, code)
      expect(response).to have_http_status(:unprocessable_content)
      expect(error_code).to eq("auth.account_unavailable")
      expect(ApiSession.count).to eq(0)
      token, code = request_phone_code(number)
      verify_phone_session(token, code)
      expect(response).to have_http_status(:ok)
    end

    it "needs encryption for a new sign-in only (T49, O8)" do
      phone_sign_in!(user)
      allow(EncryptionReadiness).to receive(:ready?).and_return(false)
      request_phone_code(number)
      expect(response).to have_http_status(:not_found)
      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:ok)
    end

    it "needs a live phone channel and a configured origin; existing sessions go on without them" do
      csrf = phone_sign_in!(user)
      allow(Messaging).to receive(:live?).and_call_original
      %w[sms whatsapp].each { |channel| allow(Messaging).to receive(:live?).with(channel).and_return(false) }

      request_phone_code(number)
      expect(response).to have_http_status(:not_found)
      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:ok)
      get "/api/v1/auth/phone_otp/csrf", as: :json
      expect(data["csrf_token"]).to eq(csrf)

      allow(Messaging).to receive(:live?).and_call_original
      allow(OrganizationAccess::Identity::PhoneSignInOrigin).to receive(:trusted).and_return(nil)
      request_phone_code(number, headers: {})
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "limits" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original
    end

    it "limits starts per IP and number, and steps per IP" do
      5.times { request_phone_code("+201066666666") }
      expect(response).to have_http_status(:accepted)
      request_phone_code("+201066666666")
      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers).to include("Retry-After")
      expect(response.headers["Cache-Control"]).to include("no-store")

      30.times { verify_phone_session("x", "123456") }
      expect(response).to have_http_status(:unprocessable_content)
      verify_phone_session("x", "123456")
      expect(response).to have_http_status(:too_many_requests)
    end

    it "counts every E.164 spelling of one number in one bucket (trunk 0 kept or not)" do
      3.times { request_phone_code("+201066666666") }
      2.times { request_phone_code("+2001066666666") }
      expect(response).to have_http_status(:accepted)
      request_phone_code("+2001066666666")
      expect(response).to have_http_status(:too_many_requests)
    end

    it "counts the spellings of one number as one identifier for the CAPTCHA" do
      allow(OrganizationAccess::Identity::Flags).to receive(:captcha_distinct_identifiers_per_ip).and_return(1)
      request_phone_code(number)
      request_phone_code(number.sub("+20", "+200"))
      expect(response).to have_http_status(:accepted)
    end

    it "asks for a CAPTCHA after many different numbers from one address" do
      allow(OrganizationAccess::Identity::Flags).to receive(:captcha_distinct_identifiers_per_ip).and_return(1)
      request_phone_code(number)
      request_phone_code("+201066666666")
      expect(response).to have_http_status(:too_many_requests)
      expect(error_code).to eq("otp.captcha_required")
    end
  end
end
