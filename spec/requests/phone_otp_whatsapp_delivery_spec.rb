require "rails_helper"

# Phone sign-in over the REAL WhatsApp delivery path, end to end, with Meta
# replaced at the HTTP transport only (Messaging::Adapters::MetaWhatsapp
# .with_transport): API start → DeliverCodeJob → Messaging → Meta adapter →
# Graph API request → signed status webhook → verify → API-only session.
#
# The channel configuration is the production activation shape
# (docs/operations/whatsapp_otp_activation.md §5): whatsapp on meta_whatsapp,
# enabled and live, SMS not available (no SMS provider), one country list.
# Every credential is a per-run placeholder; nothing reaches Meta.
RSpec.describe "Phone sign-in over WhatsApp (Meta adapter, fake transport)", type: :request do
  include ActiveJob::TestHelper

  let(:number)   { "+201012345678" }
  let(:business) { create(:business, phone_country: "EG", default_locale: "en") }
  let!(:user)    { phone_user!(number, status: "verified", business: business, preferred_locale: "en") }
  let(:meta_requests) { [] }
  let(:meta_replies)  { [] } # queued replies; default: accepted with a new wamid

  let(:transport) do
    lambda do |request|
      meta_requests << request
      reply = meta_replies.shift || { code: 200, body: { "messages" => [ { "id" => "wamid.#{SecureRandom.hex(6)}" } ] } }
      Messaging::Adapters::MetaWhatsapp::HttpResponse.new(code: reply[:code], body: JSON.generate(reply[:body]))
    end
  end

  let(:production_shape) do
    countries = %w[EG SA]
    { providers: { meta_whatsapp: { api_version: "v27.0",
                                    templates: { verification_code: { name: "test_auth_template",
                                                                      languages: { en: "en_US", ar: "ar" } } } } },
      channels: {
        whatsapp: { adapter: "meta_whatsapp", enabled: true, live: true, daily_budget: 200, failure_threshold: 5,
                    failure_cooldown_seconds: 300, allowed_countries: countries },
        sms: { adapter: "fake", enabled: false, live: false, daily_budget: 1000, failure_threshold: 5,
               failure_cooldown_seconds: 300, allowed_countries: countries },
        email: { adapter: "fake", enabled: true, live: true, daily_budget: 2000 }
      } }
  end

  before do
    create_phone_switch!(enabled: true)
    stub_meta_credentials(access_token: MetaWhatsappHelpers::META_TEST_ACCESS_TOKEN, phone_number_id: "100000000000001",
                          app_secret: MetaWhatsappHelpers::META_TEST_SECRET,
                          webhook_verify_token: MetaWhatsappHelpers::META_TEST_VERIFY_TOKEN)
    Messaging::Config.reload!
    allow(Rails.application).to receive(:config_for).and_call_original
    allow(Rails.application).to receive(:config_for).with(:messaging).and_return(production_shape)
    Messaging::Adapters::Fake.clear!
  end

  after { Messaging::Config.reload! }

  around { |example| Messaging::Adapters::MetaWhatsapp.with_transport(transport) { example.run } }

  def data = response.parsed_body["data"]
  def error_code = response.parsed_body.dig("error", "details", 0, "code")

  def start(phone, ip: "203.0.113.10")
    perform_enqueued_jobs do
      post "/api/v1/auth/phone_otp", params: { phone: phone }, headers: phone_browser_headers,
                                     env: { "REMOTE_ADDR" => ip }, as: :json
    end
    data&.fetch("challenge_token", nil)
  end

  def meta_payload(request) = JSON.parse(request.body)
  # The code, read where only Meta would see it: the template's body parameter.
  def code_in(request) = meta_payload(request).dig("template", "components", 0, "parameters", 0, "text")
  def wamid_of(index) = Messaging::Delivery.where(channel: "whatsapp").order(:id)[index].provider_message_id

  def webhook(wamid, status, error_code: nil)
    raw = JSON.generate(meta_notification(statuses: [ meta_status(wamid, status, error_code: error_code) ]))
    perform_enqueued_jobs do
      post "/webhooks/meta/whatsapp", params: raw,
                                      headers: { "CONTENT_TYPE" => "application/json", "X-Hub-Signature-256" => meta_signature(raw) }
    end
    expect(response).to have_http_status(:ok)
  end

  def challenge_for(_token) = Verification::Challenge.order(:id).last

  it "is the production activation shape: WhatsApp live on Meta, SMS not available" do
    expect(Messaging.available?("whatsapp")).to be(true)
    expect(Messaging.available?("sms")).to be(false)
    expect(OrganizationAccess::Identity::Flags.phone_sign_in_offered?).to be(true)
  end

  it "delivers the code through Meta, tracks the delivery webhook and signs in with an API-only session" do
    token = start(number)

    expect(response).to have_http_status(:accepted)
    request = meta_requests.sole
    payload = meta_payload(request)
    expect(request.uri.to_s).to eq("https://graph.facebook.com/v27.0/100000000000001/messages")
    expect(request["Authorization"]).to eq("Bearer #{MetaWhatsappHelpers::META_TEST_ACCESS_TOKEN}")
    expect(payload).to include("to" => "201012345678", "type" => "template")
    expect(payload["template"]).to include("name" => "test_auth_template", "language" => { "code" => "en_US" })
    code = code_in(request)
    expect(code).to match(/\A\d{6}\z/)
    expect(response.body).not_to include(code)
    expect(Messaging::Adapters::Fake.inbox).to be_empty # nothing by SMS

    webhook(wamid_of(0), "sent")
    webhook(wamid_of(0), "delivered")
    expect(Messaging::DeliveryEvent.pluck(:status)).to contain_exactly("accepted", "delivered")
    # The phone sign-in handle never discloses delivery progress (decoy parity).
    expect(Verification::Challenge.sole.delivery_state).to eq("delivered")

    verify_phone_session(token, code)
    expect(response).to have_http_status(:ok), response.body
    expect(data.dig("user", "id")).to eq(user.id)
    expect(set_cookie_lines.grep(/\A#{Regexp.escape(phone_cookie_name)}=/).size).to eq(1)
    expect_no_html_cookies

    verify_phone_session(token, code) # single use
    expect(error_code).to eq("otp.invalid")
  end

  it "treats an equivalent E.164 spelling (trunk 0 kept) as the same number: one recipient, one account, one limit bucket" do
    token = start("+2001012345678")

    expect(response).to have_http_status(:accepted)
    expect(meta_payload(meta_requests.sole)["to"]).to eq("201012345678")
    verify_phone_session(token, code_in(meta_requests.sole))
    expect(response).to have_http_status(:ok)
    expect(data.dig("user", "id")).to eq(user.id)
  end

  it "refuses a number of the right shape that is no valid number before any account query or Meta request" do
    expect(OrganizationAccess::Identity::PhoneSignInAccounts).not_to receive(:eligible_for)
    start("+20101234567")

    expect(response).to have_http_status(:unprocessable_content)
    expect(error_code).to eq("otp.invalid_destination")
    expect(meta_requests).to be_empty
  end

  it "sends a real code to a number nobody holds, and the code then answers no_account without a session" do
    stranger = "+201112223344"
    token = start(stranger)
    expect(response).to have_http_status(:accepted)
    expect(meta_payload(meta_requests.sole)["to"]).to eq("201112223344")

    verify_phone_session(token, code_in(meta_requests.sole))
    expect(error_code).to eq("auth.no_account")
    expect(ApiSession.count).to eq(0)
  end

  it "never signs in one of two accounts sharing a number" do
    phone_user!("01012345678", status: "verified", business: create(:business, phone_country: "EG")) # same number, national form
    token = start(number)
    verify_phone_session(token, code_in(meta_requests.sole))

    expect(error_code).to eq("auth.account_unavailable")
    expect(ApiSession.count).to eq(0)
  end

  it "on an immediate recipient rejection (not on WhatsApp) sends nothing else, voids the code and lets the user resend" do
    meta_replies << { code: 400, body: { "error" => { "code" => 131_026, "message" => "Message undeliverable" } } }
    token = start(number)

    expect(response).to have_http_status(:accepted)
    expect(data).to include("delivery_state" => "queued") # the answer never tells
    rejected_code = code_in(meta_requests.sole)
    expect(Messaging::Adapters::Fake.inbox).to be_empty
    expect(challenge_for(token).delivery_state).to eq("failed")
    expect(Messaging::CircuitBreaker.status("whatsapp").state).to eq("closed")

    verify_phone_session(token, rejected_code)
    expect(error_code).to eq("otp.invalid")

    travel 61.seconds
    perform_enqueued_jobs { post "/api/v1/auth/phone_otp/resend", params: { challenge_token: token }, headers: phone_browser_headers, as: :json }
    expect(response).to have_http_status(:accepted)
    verify_phone_session(token, code_in(meta_requests.last))
    expect(response).to have_http_status(:ok)
  end

  it "voids a delivered code when Meta reports a late failure, and never falls back to SMS without an SMS provider" do
    token = start(number)
    code = code_in(meta_requests.sole)

    webhook(wamid_of(0), "failed", error_code: 131_026)

    expect(challenge_for(token).delivery_state).to eq("failed")
    expect(Messaging::Adapters::Fake.inbox).to be_empty
    verify_phone_session(token, code)
    expect(error_code).to eq("otp.invalid")
  end

  it "retries a transient Meta error with a new code, and only the delivered code works" do
    meta_replies << { code: 503, body: {} }
    token = start(number)

    expect(meta_requests.size).to eq(2)
    first, second = meta_requests.map { |request| code_in(request) }
    expect(challenge_for(token).delivery_state).to eq("submitted")

    verify_phone_session(token, first) unless first == second
    expect(error_code).to eq("otp.invalid") unless first == second
    verify_phone_session(token, second)
    expect(response).to have_http_status(:ok)
  end

  it "stops paying for codes to one number after the silent per-number cap, while every answer stays the same" do
    7.times { |i| start(number, ip: "203.0.113.#{20 + i}") }

    expect(response).to have_http_status(:accepted)
    expect(meta_requests.size).to eq(Verification::Policy::DESTINATION_PER_HOUR)
  end

  it "opens the circuit breaker on repeated provider-wide failures (e.g. an expired token) and stops calling Meta" do
    6.times { meta_replies << { code: 401, body: { "error" => { "code" => 190 } } } }
    5.times { |i| start("+2010000000#{10 + i}", ip: "203.0.113.#{40 + i}") }
    expect(meta_requests.size).to eq(5)
    expect(Messaging::CircuitBreaker.status("whatsapp").state).to eq("open")

    start("+201000000099", ip: "203.0.113.60")
    expect(meta_requests.size).to eq(5)
    expect(response).not_to have_http_status(:accepted) # no channel: the same answer for every number
  end

  it "ignores a status webhook with a wrong signature" do
    start(number)
    raw = JSON.generate(meta_notification(statuses: [ meta_status(wamid_of(0), "failed", error_code: 131_026) ]))
    post "/webhooks/meta/whatsapp", params: raw,
                                    headers: { "CONTENT_TYPE" => "application/json",
                                               "X-Hub-Signature-256" => meta_signature(raw, secret: "wrong") }

    expect(response).to have_http_status(:unauthorized)
    expect(Messaging::DeliveryEvent.count).to eq(0)
    expect(Verification::Challenge.sole.delivery_state).to eq("submitted")
  end
end
