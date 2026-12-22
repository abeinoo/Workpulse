require "rails_helper"

# Read-only OTP challenge status (POST …/status): the authoritative current
# expiry after a WhatsApp → SMS fallback, without ever changing a challenge,
# and without revealing account existence in the anonymous flows.
RSpec.describe "API OTP challenge status", type: :request do
  include ActiveJob::TestHelper

  let(:phone) { "+201012345678" }
  let(:fake)  { Messaging::Adapters::Fake }
  let(:whatsapp_code) { "111111" }
  let(:sms_code)      { "222222" }
  let(:data_keys) do
    %w[challenge_token channel delivery_channel delivery_state destination_hint expires_at resend_available_at resends_remaining]
  end

  before do
    travel_to(Time.zone.local(2026, 12, 21, 9, 0, 0))
    allow(Verification::Codes).to receive(:generate).and_return(whatsapp_code, sms_code)
  end

  def json = JSON.parse(response.body)
  def challenge_for(token, purpose) = Verification::Challenge.find_by!(public_id: OrganizationAccess::Identity::ChallengeToken.resolve(token, purpose: purpose))
  # The API renders times in the app time zone; compare instants, not strings.
  def at(value) = value && Time.zone.parse(value)
  def the_instant(time) = satisfy("be the instant #{time.iso8601}") { |value| at(value) == time }
  def error_code = json.dig("error", "details", 0, "code")

  # A Meta-style status callback for the destination's WhatsApp delivery.
  def whatsapp_callback(status:, id: SecureRandom.uuid, perform: true)
    delivery = Messaging::Delivery.where(channel: "whatsapp").order(:id).last
    payload = fake.signed_callback([ { id: id, message_id: delivery.provider_message_id, status: status,
                                       failure_kind: (status == "failed" ? "recipient" : nil),
                                       occurred_at: Time.current.iso8601 } ])
    ingest = -> { Messaging::StatusCallbacks.ingest(adapter_name: "fake", **payload) }
    perform ? perform_enqueued_jobs(&ingest) : ingest.call
  end

  describe "contact verification (signed in; delivery progress disclosed)" do
    let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :contact_verification) }
    let(:user)     { create(:user, business: business, phone_number: "01012345678", email: "a@example.com") }
    let(:path)     { "/api/v1/me/contact_verifications" }
    let(:purpose)  { "contact_verification" }

    before { sign_in user }

    def start!
      perform_enqueued_jobs { post path, params: { kind: "phone_number" }, as: :json }
      expect(response).to have_http_status(:accepted)
      json.dig("data", "challenge_token")
    end

    def status!(token)
      post "#{path}/status", params: { challenge_token: token }, as: :json
    end

    def confirm(token, code)
      post "#{path}/confirm", params: { challenge_token: token, otp_code: code }, as: :json
    end

    it "answers the stored 10-minute WhatsApp expiry, never cached and never carrying a secret" do
      token = start!
      status!(token)

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to eq("no-store")
      expect(json["data"].keys).to match_array(data_keys)
      expect(json["data"]).to include("challenge_token" => token, "channel" => "whatsapp", "delivery_channel" => "whatsapp",
                                      "delivery_state" => "submitted", "expires_at" => the_instant(Time.current + 10.minutes))
      challenge = challenge_for(token, purpose)
      expect(at(json["data"]["expires_at"])).to eq(challenge.code_expires_at)
      [ whatsapp_code, challenge.code_digest, phone, "100000000000001" ].each do |secret|
        expect(response.body).not_to include(secret)
      end
      # Record ids are short numbers that random tokens can contain, so they are
      # looked for as values, not as substrings of the body.
      values = ->(node) { node.is_a?(Hash) ? node.values.flat_map(&values) : node.is_a?(Array) ? node.flat_map(&values) : [ node ] }
      expect(values.call(json).map(&:to_s)).not_to include(challenge.id.to_s, user.id.to_s)
    end

    it "follows a late WhatsApp failure on the same challenge: the replacement SMS code's own 5-minute expiry" do
      token = start!
      travel(1.minute)
      whatsapp_callback(status: "failed")

      status!(token)
      expect(json["data"]).to include("challenge_token" => token, "channel" => "whatsapp", "delivery_channel" => "sms",
                                      "delivery_state" => "submitted", "expires_at" => the_instant(Time.current + 5.minutes))
      expect(Verification::Challenge.where(purpose: purpose).count).to eq(1)

      confirm(token, whatsapp_code)
      expect(error_code).to eq("otp.invalid")
      confirm(token, sms_code)
      expect(response).to have_http_status(:ok)
    end

    it "never shows the dead WhatsApp code's expiry while the replacement is being sent" do
      token = start!
      travel(1.minute)
      whatsapp_callback(status: "failed", perform: false) # the SMS job has not run yet

      status!(token)
      expect(json["data"]).to include("delivery_channel" => "sms", "delivery_state" => "queued", "expires_at" => nil)
      confirm(token, whatsapp_code)
      expect(error_code).to eq("otp.invalid")

      perform_enqueued_jobs
      status!(token)
      expect(json["data"]).to include("delivery_state" => "submitted", "expires_at" => the_instant(Time.current + 5.minutes))
    end

    it "is not changed by duplicate or out-of-order callbacks or a stale job after the replacement" do
      token = start!
      travel(1.minute)
      whatsapp_callback(status: "failed", id: "evt-1")
      status!(token)
      after_fallback = json["data"]

      travel(20.seconds)
      whatsapp_callback(status: "failed", id: "evt-1")  # duplicate
      whatsapp_callback(status: "failed", id: "evt-2")  # same outcome, new event
      whatsapp_callback(status: "delivered")            # out of order
      Verification::DeliverCodeJob.perform_now(challenge_for(token, purpose).id) # stale job

      status!(token)
      expect(json["data"]).to eq(after_fallback)
      expect(Messaging::Delivery.where(channel: "sms").count).to eq(1)
      expect(fake.inbox.count { |m| m.channel == "sms" }).to eq(1)
    end

    it "is strictly read-only: no write, no job, no delivery — even past the challenge lifetime" do
      token = start!
      challenge = challenge_for(token, purpose)
      snapshot = -> { [ challenge.reload.attributes, Messaging::Delivery.count, enqueued_jobs.size, fake.inbox.size ] }

      expect { 3.times { status!(token) } }.not_to(change { snapshot.call })

      # The API token lives exactly as long as the challenge, so past the
      # lifetime the answer is otp.not_found (as for every other step), and
      # nothing is recorded.
      travel(Verification::Policy::CHALLENGE_LIFETIME + 1.second)
      expect { status!(token) }.not_to(change { snapshot.call })
      expect(error_code).to eq("otp.not_found")
      expect(challenge.reload.status).to eq("pending")
    end

    describe "generic errors (the same codes as the other steps)" do
      it "answers otp.not_found to a forged, other-purpose or expired token" do
        token = start!
        status!("forged")
        expect([ response.status, error_code ]).to eq([ 422, "otp.not_found" ])

        other = OrganizationAccess::Identity::ChallengeToken.generate(challenge_for(token, purpose).public_id, purpose: "contact_change")
        status!(other)
        expect(error_code).to eq("otp.not_found")

        travel(OrganizationAccess::Identity::ChallengeToken::LIFETIME + 1.second)
        status!(token)
        expect(error_code).to eq("otp.not_found")
      end

      it "answers otp.not_found to a superseded or a verified challenge" do
        older = start!
        travel(1.second)
        newer = start!
        status!(older)
        expect(error_code).to eq("otp.not_found")

        confirm(newer, otp_code_sent_to(phone))
        status!(newer)
        expect(error_code).to eq("otp.not_found")
      end

      it "answers otp.not_found to a cancelled challenge" do
        token = start!
        Verification.cancel_for_subject!(user, reason: "test")
        status!(token)
        expect(error_code).to eq("otp.not_found")
      end

      it "answers otp.locked after too many wrong codes" do
        token = start!
        Verification::Policy::MAX_ATTEMPTS.times { confirm(token, "999999") }
        status!(token)
        expect([ response.status, error_code ]).to eq([ 422, "otp.locked" ])
      end
    end

    describe "ownership and tenant isolation" do
      it "refuses another user's challenge, in the same or another business, with otp.not_found" do
        token = start!
        colleague = create(:user, business: business, phone_number: "01011111111")
        outsider  = create(:user, business: enable_otp_flow(create(:business, phone_country: "EG"), :contact_verification),
                                  phone_number: "01022222222")

        [ colleague, outsider ].each do |other|
          sign_in other
          status!(token)
          expect([ response.status, error_code ]).to eq([ 422, "otp.not_found" ])
        end
      end

      it "requires authentication" do
        token = start!
        delete "/api/v1/auth/logout"
        status!(token)
        expect(response).to have_http_status(:unauthorized)
      end
    end
  end

  describe "rate limiting (its own budget: 60 per 15 minutes)" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new # the test env cache is a null store (no limits)
      example.run
    ensure
      Rails.cache = original
    end

    it "answers 429 past 60 reads per IP and keeps the token out of the cache keys" do
      token = OrganizationAccess::Identity::ChallengeToken.generate(SecureRandom.uuid, purpose: "account_activation")
      60.times { post "/api/v1/auth/activation/status", params: { challenge_token: token }, as: :json }
      expect(error_code).to eq("otp.not_found")

      post "/api/v1/auth/activation/status", params: { challenge_token: token }, as: :json
      expect(response).to have_http_status(:too_many_requests)
      expect(Rails.cache.instance_variable_get(:@data).keys.join).not_to include(token)
    end
  end

  describe "contact change (signed in)" do
    let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :contact_change) }
    let(:user) do
      create(:user, business: business, phone_number: "01012345678", email: nil,
                    password: "secret-pass-1", password_confirmation: "secret-pass-1")
    end

    it "answers the owner's challenge and refuses everyone else's" do
      sign_in user
      perform_enqueued_jobs do
        post "/api/v1/me/contact_changes", params: { kind: "phone_number", new_value: "01033333333",
                                                     current_password: "secret-pass-1" }, as: :json
      end
      expect(response).to have_http_status(:accepted)
      token = json.dig("data", "challenge_token")

      post "/api/v1/me/contact_changes/status", params: { challenge_token: token }, as: :json
      expect(response).to have_http_status(:ok)
      expect(json["data"]).to include("delivery_channel" => "whatsapp", "expires_at" => the_instant(Time.current + 10.minutes))

      sign_in create(:user, business: business, phone_number: "01044444444")
      post "/api/v1/me/contact_changes/status", params: { challenge_token: token }, as: :json
      expect(error_code).to eq("otp.not_found")
    end
  end

  describe "registration (anonymous; the registration challenge token is the capability)" do
    let(:business) { registration_business(name: "Gedo") }
    let!(:link)    { registration_link_for(business) }

    it "answers the stored expiry and refuses a forged token" do
      perform_enqueued_jobs do
        post "/api/v1/registration_requests", params: { registration_token: link.token, first_name: "A", last_name: "B",
                                                        phone_number: "01055555555" }, as: :json
      end
      expect(response).to have_http_status(:accepted)
      token = json.dig("data", "challenge_token")

      post "/api/v1/registration_requests/status", params: { challenge_token: token }, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to eq("no-store")
      expect(json["data"]).to include("challenge_token" => token, "delivery_channel" => "whatsapp",
                                      "expires_at" => the_instant(Time.current + 10.minutes))

      post "/api/v1/registration_requests/status", params: { challenge_token: "forged" }, as: :json
      expect([ response.status, error_code ]).to eq([ 422, "otp.not_found" ])
      expect(response.headers["Cache-Control"]).to eq("no-store")
    end
  end

  # Account activation never reveals whether the account exists: a real and an
  # unknown identifier (decoy) get byte-identical status answers (but for the
  # token and the masked hint, which echo what was typed), whatever happened to
  # the real delivery.
  describe "account activation (anonymous; account existence never disclosed)" do
    let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :account_activation) }
    let(:unknown)  { "+201099999999" }

    before { create(:user, :unregistered, business: business, phone_number: "01012345678", email: nil) }

    def start(identifier)
      perform_enqueued_jobs { post "/api/v1/auth/activation", params: { identifier: identifier }, as: :json }
      expect(response).to have_http_status(:accepted)
      json["data"]
    end

    def status_answer(token)
      post "/api/v1/auth/activation/status", params: { challenge_token: token }, as: :json
      [ response.status, response.headers["Cache-Control"], json["data"]&.except("challenge_token", "destination_hint"),
        json.dig("error", "details", 0, "code") ]
    end

    def comparable(data) = data.except("challenge_token", "destination_hint")

    it "answers identically for real and unknown identifiers, with an expiry never later than the real code's" do
      real  = start(phone)
      decoy = start(unknown)
      expect(comparable(real)).to eq(comparable(decoy))
      expect(comparable(real)).to include("channel" => "whatsapp", "delivery_channel" => "whatsapp",
                                          "delivery_state" => "queued", "expires_at" => the_instant(Time.current + 5.minutes))

      real_answer = status_answer(real["challenge_token"])
      expect(real_answer).to eq(status_answer(decoy["challenge_token"]))
      expect(real_answer.first(2)).to eq([ 200, "no-store" ])
      expect(Time.zone.parse(real_answer[2]["expires_at"]))
        .to be <= challenge_for(real["challenge_token"], "account_activation").code_expires_at
    end

    it "stays identical after the real WhatsApp delivery fails late and SMS replaces the code" do
      real  = start(phone)
      decoy = start(unknown)
      travel(1.minute)
      whatsapp_callback(status: "failed")
      expect(fake.last_to(phone).channel).to eq("sms") # the real account got a replacement SMS code

      real_answer = status_answer(real["challenge_token"])
      expect(real_answer).to eq(status_answer(decoy["challenge_token"]))
      expect(real_answer[2]).to include("delivery_state" => "queued", "delivery_channel" => "whatsapp")
      expect(Time.zone.parse(real_answer[2]["expires_at"]))
        .to be <= challenge_for(real["challenge_token"], "account_activation").code_expires_at
    end

    it "gives the same errors for real and unknown identifiers (superseded, locked, past the lifetime)" do
      outcomes = [ phone, unknown ].map do |identifier|
        older = start(identifier)["challenge_token"]
        travel(1.second)
        newer = start(identifier)["challenge_token"]
        superseded = status_answer(older)
        Verification::Policy::MAX_ATTEMPTS.times do
          post "/api/v1/auth/activation/verify", params: { challenge_token: newer, otp_code: "999999" }, as: :json
        end
        locked = status_answer(newer)
        fresh = start(identifier)["challenge_token"]
        expired = travel(Verification::Policy::CHALLENGE_LIFETIME + 1.second) { status_answer(fresh) }
        [ superseded, locked, expired ]
      end

      expect(outcomes.first.map(&:last)).to eq(%w[otp.not_found otp.locked otp.not_found])
      expect(outcomes.last).to eq(outcomes.first)
    end
  end

  # Every status answer is uncacheable, not only the 200 and OTP errors: a bad
  # or missing token, an unauthenticated call and a rate-limited one too.
  describe "never cached, whatever the outcome" do
    status_paths = %w[/api/v1/auth/activation/status /api/v1/registration_requests/status
                      /api/v1/me/contact_verifications/status /api/v1/me/contact_changes/status]

    status_paths.each do |status_path|
      it "#{status_path}: a missing token answers 400 with no-store" do
        sign_in create(:user) if status_path.include?("/me/")
        post status_path, params: {}, as: :json

        expect(response).to have_http_status(:bad_request)
        expect(response.headers["Cache-Control"]).to eq("no-store")
      end

      it "#{status_path}: a rate-limited call answers 429 with no-store" do
        sign_in create(:user) if status_path.include?("/me/")
        allow(Api::RateLimitStore).to receive(:increment).and_return(61)
        post status_path, params: { challenge_token: "anything" }, as: :json

        expect(response).to have_http_status(:too_many_requests)
        expect(response.headers["Cache-Control"]).to eq("no-store")
      end
    end

    %w[/api/v1/me/contact_verifications/status /api/v1/me/contact_changes/status].each do |status_path|
      it "#{status_path}: an unauthenticated call answers 401 with no-store" do
        post status_path, params: { challenge_token: "anything" }, as: :json

        expect(response).to have_http_status(:unauthorized)
        expect(response.headers["Cache-Control"]).to eq("no-store")
      end
    end
  end
end
