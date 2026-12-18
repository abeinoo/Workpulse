require "rails_helper"

# Meta WhatsApp Cloud API webhook (owner decisions D1–D5, 2026-12-17).
# Every credential below is a per-run test placeholder (spec/support/meta_whatsapp_helpers.rb).
RSpec.describe "Meta WhatsApp webhook", type: :request do
  include ActiveJob::TestHelper

  let(:path)  { "/webhooks/meta/whatsapp" }
  let(:phone) { "+201012345678" }
  let(:log)   { StringIO.new }

  before { travel_to(Time.zone.local(2026, 12, 17, 9, 0, 0)) }

  # Every log line the request writes at Production's level (info; SQL debug lines
  # with bind values never reach the Production log).
  # (Rails request log, controller, listeners.)
  around do |example|
    capture = ActiveSupport::Logger.new(log)
    capture.level = :info
    Rails.logger.broadcast_to(capture)
    example.run
  ensure
    Rails.logger.stop_broadcasting_to(capture)
  end

  # `via:` — request headers as they arrive at Rails, e.g. the X-Forwarded-For
  # Nginx and Thruster build; `peer:` — the address Puma sees (REMOTE_ADDR).
  def handshake(mode: "subscribe", token: MetaWhatsappHelpers::META_TEST_VERIFY_TOKEN, challenge: "1158201444",
                via: {}, peer: "127.0.0.1", to: path)
    query = { "hub.mode" => mode, "hub.verify_token" => token, "hub.challenge" => challenge }.compact
    get to, params: query, headers: via, env: { "REMOTE_ADDR" => peer }
  end

  def notify(payload, signature: :valid, content_type: "application/json", via: {}, peer: "127.0.0.1")
    raw = payload.is_a?(String) ? payload : JSON.generate(payload)
    headers = { "CONTENT_TYPE" => content_type }.merge(via)
    headers["X-Hub-Signature-256"] = signature == :valid ? meta_signature(raw) : signature if signature
    post path, params: raw, headers: headers, env: { "REMOTE_ADDR" => peer }
  end

  # Swaps the null test cache for a real store, so rate limits apply.
  def with_rate_limits
    original = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    yield
  ensure
    Rails.cache = original
  end

  # A delivery recorded as sent through Meta (provider message id = wamid).
  def meta_delivery(wamid: "wamid.HBgM#{SecureRandom.hex(6)}", channel: "whatsapp")
    Messaging::Delivery.create!(channel: channel, category: "notice", provider: "meta_whatsapp", template: "verification_code",
                                destination_digest: "spec-digest", status: "sent", provider_message_id: wamid)
  end

  # Outside /api (decision D5), so not in the API authorization-enforcement register:
  # these two actions, and how each authenticates, are pinned here instead.
  describe "realm" do
    it "routes exactly GET and POST /webhooks/meta/whatsapp, on a session-less controller" do
      webhook_routes = Rails.application.routes.routes.select { |r| r.path.spec.to_s.start_with?("/webhooks") }
      expect(webhook_routes.map { |r| [ r.verb, r.path.spec.to_s, "#{r.defaults[:controller]}##{r.defaults[:action]}" ] })
        .to contain_exactly([ "GET", "/webhooks/meta/whatsapp", "webhooks/meta_whatsapp#verify" ],
                            [ "POST", "/webhooks/meta/whatsapp", "webhooks/meta_whatsapp#receive" ])
      expect(Webhooks::MetaWhatsappController.superclass).to eq(ActionController::API)
      expect(Webhooks::MetaWhatsappController.ancestors).not_to include(Pundit::Authorization)
    end
  end

  describe "GET (subscription handshake)" do
    before { stub_meta_callback_credentials }

    it "echoes the challenge as plain text for the configured token" do
      handshake
      expect(response).to have_http_status(:ok)
      expect(response.body).to eq("1158201444")
      expect(response.media_type).to eq("text/plain")
    end

    it "is forbidden for a wrong token, a wrong mode or a challenge outside the allowed shape" do
      handshake(token: "wrong")
      expect(response).to have_http_status(:forbidden)
      handshake(mode: "unsubscribe")
      expect(response).to have_http_status(:forbidden)
      handshake(challenge: "<script>alert(1)</script>")
      expect(response).to have_http_status(:forbidden)
      handshake(challenge: "a" * 129)
      expect(response).to have_http_status(:forbidden)
      expect(response.body).to be_empty
    end

    it "is a bad request when a parameter is missing" do
      %i[mode token challenge].each do |missing|
        handshake(missing => nil)
        expect(response).to have_http_status(:bad_request)
      end
    end

    it "is forbidden when no verify token is configured, even for an empty token" do
      stub_meta_credentials(app_secret: MetaWhatsappHelpers::META_TEST_SECRET)
      handshake(token: "anything")
      expect(response).to have_http_status(:forbidden)
    end

    it "keeps the verify token and challenge out of every log line" do
      handshake
      expect(log.string).to include("/webhooks/meta/whatsapp")
      expect(log.string).not_to include(MetaWhatsappHelpers::META_TEST_VERIFY_TOKEN)
      expect(log.string).not_to include("1158201444")
    end

    it "keeps the verify token out of the log on the path variants the router also accepts" do
      %w[//webhooks/meta/whatsapp /webhooks/meta/whatsapp/].each do |variant|
        handshake(to: variant)
        expect(response).to have_http_status(:ok), variant
      end
      expect(log.string).not_to include(MetaWhatsappHelpers::META_TEST_VERIFY_TOKEN)
      expect(log.string).not_to include("1158201444")
    end

    it "is rate limited per client" do
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      30.times { handshake(token: "wrong") }
      expect(response).to have_http_status(:forbidden)
      handshake
      expect(response).to have_http_status(:too_many_requests)
    ensure
      Rails.cache = original
    end

    it "needs no session, cookie or CSRF token and sets no cookie" do
      handshake
      expect(response).to have_http_status(:ok)
      expect(response.headers["Set-Cookie"]).to be_nil
    end
  end

  describe "POST (notifications)" do
    before { stub_meta_callback_credentials }

    it "records a signed status update once and answers 200 with an empty body" do
      delivery = meta_delivery
      payload = meta_notification(statuses: [ meta_status(delivery.provider_message_id, "delivered") ])

      notify(payload)
      expect(response).to have_http_status(:ok)
      expect(response.body).to be_empty
      notify(payload) # Meta's retry of the same notification
      expect(response).to have_http_status(:ok)

      expect(Messaging::DeliveryEvent.sole).to have_attributes(
        delivery_id: delivery.id, provider: "meta_whatsapp",
        provider_event_id: "#{delivery.provider_message_id}:delivered", status: "delivered"
      )
      expect(log.string).to include("outcome=ok recorded=1 duplicates=0")
      expect(log.string).to include("outcome=ok recorded=0 duplicates=1")
    end

    it "records sent, delivered and read in any order, each once" do
      delivery = meta_delivery
      wamid = delivery.provider_message_id
      notify(meta_notification(statuses: [ meta_status(wamid, "read") ]))
      notify(meta_notification(statuses: [ meta_status(wamid, "sent"), meta_status(wamid, "delivered") ]))
      notify(meta_notification(statuses: [ meta_status(wamid, "delivered") ]))

      expect(Messaging::DeliveryEvent.where(delivery: delivery).pluck(:status)).to contain_exactly("read", "accepted", "delivered")
    end

    it "refuses a missing, malformed or wrong signature with 401 and records nothing" do
      delivery = meta_delivery
      payload = meta_notification(statuses: [ meta_status(delivery.provider_message_id, "delivered") ])
      raw = JSON.generate(payload)

      [ nil, "garbage", "sha256=#{'0' * 64}", meta_signature(raw, secret: "not-the-secret"),
        meta_signature(raw.sub("delivered", "read")) ].each do |signature|
        notify(raw, signature: signature)
        expect(response).to have_http_status(:unauthorized), signature.inspect
        expect(response.body).to be_empty
      end
      expect(Messaging::DeliveryEvent.count).to eq(0)
      expect(log.string).to include("outcome=invalid_signature")
    end

    it "refuses malformed JSON with a bad signature (401) and acknowledges it with a valid one (200)" do
      notify("{not json", signature: "sha256=#{'1' * 64}")
      expect(response).to have_http_status(:unauthorized)
      notify("{not json")
      expect(response).to have_http_status(:ok)
      expect(Messaging::DeliveryEvent.count).to eq(0)
    end

    it "acknowledges an incoming user message and drops it: nothing stored, no reply" do
      inbound = [ { "from" => "201012345678", "id" => "wamid.IN1", "timestamp" => Time.current.to_i.to_s,
                    "type" => "text", "text" => { "body" => "my secret reply 7731" } } ]
      expect {
        perform_enqueued_jobs { notify(meta_notification(messages: inbound)) }
      }.not_to change { [ Messaging::DeliveryEvent.count, Messaging::Delivery.count ] }
      expect(response).to have_http_status(:ok)
      expect(Messaging::Adapters::Fake.inbox).to be_empty
      expect(log.string).not_to include("my secret reply 7731")
    end

    it "acknowledges unknown message ids, other fields and unexpected shapes without recording" do
      notify(meta_notification(statuses: [ meta_status("wamid.UNKNOWN", "delivered") ]))
      expect(response).to have_http_status(:ok)
      expect(log.string).to include("unknown=1")
      notify(meta_notification(statuses: [ meta_status("wamid.X", "sent") ], field: "message_template_status_update"))
      expect(response).to have_http_status(:ok)
      notify({ "unexpected" => [ 1, { "a" => nil } ] })
      expect(response).to have_http_status(:ok)
      expect(Messaging::DeliveryEvent.count).to eq(0)
    end

    it "accepts a signed body of exactly 256 KiB" do
      skeleton = JSON.generate({ "object" => "whatsapp_business_account", "pad" => "" })
      raw = skeleton.sub('"pad":""', %("pad":"#{'x' * (256.kilobytes - skeleton.bytesize)}"))
      expect(raw.bytesize).to eq(256.kilobytes)
      notify(raw)
      expect(response).to have_http_status(:ok)
      expect(log.string).to include("outcome=ok")
    end

    it "refuses 256 KiB + 1 with 413 before Rails or the adapter parses or verifies it" do
      skeleton = JSON.generate({ "object" => "whatsapp_business_account", "pad" => "" })
      raw = skeleton.sub('"pad":""', %("pad":"#{'x' * (256.kilobytes + 1 - skeleton.bytesize)}"))
      allow(ActiveSupport::JSON).to receive(:decode).and_call_original
      allow(Messaging::StatusCallbacks).to receive(:ingest).and_call_original

      notify(raw)

      expect(response).to have_http_status(413)
      expect(response.body).to be_empty
      expect(ActiveSupport::JSON).not_to have_received(:decode)
      expect(Messaging::StatusCallbacks).not_to have_received(:ingest)
      expect(log.string).to include("meta_whatsapp_webhook rejected status=413 reason=body_too_large")
    end

    it "never lets Rails parse the unauthenticated body: a valid-JSON body with a bad signature is not decoded" do
      raw = JSON.generate(meta_notification(statuses: [ meta_status("wamid.NOPARSE", "delivered") ]))
      allow(ActiveSupport::JSON).to receive(:decode).and_call_original
      allow(JSON).to receive(:parse).and_call_original

      notify(raw, signature: "sha256=#{'0' * 64}")

      expect(response).to have_http_status(:unauthorized)
      expect(ActiveSupport::JSON).not_to have_received(:decode)
      expect(JSON).not_to have_received(:parse)
      expect(log.string.lines.grep(/Parameters:/).join).not_to include("entry")
    end

    it "refuses an oversized body (413), a non-JSON content type (415) and an empty unsigned body (401)" do
      big = JSON.generate({ "object" => "whatsapp_business_account", "pad" => "x" * 300.kilobytes })
      notify(big)
      expect(response).to have_http_status(413)

      notify("object=whatsapp_business_account", content_type: "application/x-www-form-urlencoded")
      expect(response).to have_http_status(:unsupported_media_type)

      post path, headers: { "CONTENT_TYPE" => "application/json" }
      expect(response).to have_http_status(:unauthorized)
      expect(Messaging::DeliveryEvent.count).to eq(0)
    end

    it "answers 404 while no App Secret is configured, whatever the signature" do
      stub_meta_credentials(webhook_verify_token: MetaWhatsappHelpers::META_TEST_VERIFY_TOKEN)
      notify(meta_notification(statuses: [ meta_status("wamid.A", "sent") ]), signature: "sha256=#{'0' * 64}")
      expect(response).to have_http_status(:not_found)
    end

    it "answers 500 when a listener failed, so Meta retries (listeners are idempotent)" do
      delivery = meta_delivery
      Messaging::StatusCallbacks.subscribe("spec-failing", ->(_) { raise "boom +201012345678" })
      notify(meta_notification(statuses: [ meta_status(delivery.provider_message_id, "delivered") ]))
      expect(response).to have_http_status(:internal_server_error)
      expect(response.body).to be_empty
      expect(log.string).not_to include("+201012345678")
    ensure
      Messaging::StatusCallbacks.unsubscribe("spec-failing")
    end

    it "keeps the App Secret, signature, payload values, wamid and phone numbers out of every log line" do
      delivery = meta_delivery
      payload = meta_notification(statuses: [ meta_status(delivery.provider_message_id, "failed", error_code: 131_026) ])
      raw = JSON.generate(payload)
      notify(raw)

      expect(response).to have_http_status(:ok)
      parameters_line = log.string.lines.grep(/Parameters:/).join # routing keys only: the body is never parsed
      expect(parameters_line).to include("[FILTERED]")
      expect(parameters_line).not_to match(/object|entry|statuses/)
      [ MetaWhatsappHelpers::META_TEST_SECRET, meta_signature(raw).delete_prefix("sha256="), delivery.provider_message_id,
        "201012345678", "15550000000", "100000000000001", "Message undeliverable" ].each do |secret|
        expect(log.string).not_to include(secret)
      end
    end

    it "does not count a recipient failure towards the WhatsApp circuit breaker, but counts a provider one" do
      recipient = meta_delivery
      provider  = meta_delivery
      notify(meta_notification(statuses: [ meta_status(recipient.provider_message_id, "failed", error_code: 131_050) ]))
      expect(Messaging::ChannelState.for!("whatsapp").consecutive_failures).to eq(0)
      notify(meta_notification(statuses: [ meta_status(provider.provider_message_id, "failed", error_code: 131_042) ]))
      expect(Messaging::ChannelState.for!("whatsapp").consecutive_failures).to eq(1)
    end
  end

  # Behind the deployed proxy chain (Nginx → Thruster → Puma, docs/operations/
  # meta_whatsapp_configuration.md §5) Puma sees Thruster on loopback, and
  # X-Forwarded-For arrives as "<whatever the client sent>, <address Nginx saw>,
  # <Docker gateway>". Only the address Nginx saw may choose the bucket.
  describe "rate-limit keys behind the proxy" do
    let(:proxied) { ->(client, spoofed = nil) { { "X-Forwarded-For" => [ spoofed, client, "172.18.0.1" ].compact.join(", ") } } }

    before do
      stub_meta_callback_credentials
      allow(Api::RateLimitStore).to receive(:increment).and_call_original
    end

    def bucket(name, client) = "rate-limit:webhooks/meta_whatsapp:meta-whatsapp-webhook-#{name}:#{client}"

    it "keys each client on the address Nginx saw, not on the proxy, so clients do not share a limit" do
      with_rate_limits do
        30.times { handshake(token: "wrong", via: proxied.("203.0.113.10")) }
        handshake(via: proxied.("203.0.113.10"))
        expect(response).to have_http_status(:too_many_requests)

        handshake(via: proxied.("203.0.113.11"))
        expect(response).to have_http_status(:ok)
      end
      expect(Api::RateLimitStore).to have_received(:increment).with(bucket("verify", "203.0.113.10"), 1, expires_in: 1.hour).exactly(31).times
      expect(Api::RateLimitStore).to have_received(:increment).with(bucket("verify", "203.0.113.11"), 1, expires_in: 1.hour).once
    end

    it "ignores X-Forwarded-For entries a client adds in front: they cannot rotate its bucket" do
      with_rate_limits do
        30.times { |i| handshake(token: "wrong", via: proxied.("203.0.113.10", "198.51.100.#{i + 1}")) }
        handshake(via: proxied.("203.0.113.10", "198.51.100.200"))
        expect(response).to have_http_status(:too_many_requests)
      end
      expect(Api::RateLimitStore).not_to have_received(:increment).with(a_string_including("198.51.100."), any_args)
    end

    it "keys a peer that is not a trusted proxy on its own address and ignores its forwarded headers" do
      with_rate_limits do
        30.times { |i| handshake(token: "wrong", peer: "203.0.113.50", via: { "X-Forwarded-For" => "198.51.100.#{i + 1}" }) }
        handshake(peer: "203.0.113.50", via: { "X-Forwarded-For" => "198.51.100.77" })
        expect(response).to have_http_status(:too_many_requests)
      end
      expect(Api::RateLimitStore).to have_received(:increment).with(bucket("verify", "203.0.113.50"), 1, expires_in: 1.hour).exactly(31).times
    end

    it "keeps GET handshake and POST notification limits in separate buckets" do
      with_rate_limits do
        31.times { handshake(token: "wrong", via: proxied.("203.0.113.10")) }
        expect(response).to have_http_status(:too_many_requests)

        notify(meta_notification(statuses: [ meta_status("wamid.SEP", "sent") ]), via: proxied.("203.0.113.10"))
        expect(response).to have_http_status(:ok)
      end
      expect(Api::RateLimitStore).to have_received(:increment).with(bucket("receive", "203.0.113.10"), 1, expires_in: 1.minute).once
    end

    it "refuses contradicting Client-IP / X-Forwarded-For headers before the controller (Rails' spoofing check)" do
      expect {
        notify(meta_notification(statuses: [ meta_status("wamid.SPOOF", "sent") ]),
               via: proxied.("203.0.113.10").merge("Client-IP" => "198.51.100.9"))
      }.to raise_error(ActionDispatch::RemoteIp::IpSpoofAttackError)
      expect(Api::RateLimitStore).not_to have_received(:increment)
      expect(Messaging::DeliveryEvent.count).to eq(0)
    end
  end

  # The full OTP path with WhatsApp routed through the Meta adapter (configuration
  # and HTTP stubbed for the example only): send → Meta callback → SMS fallback.
  describe "OTP delivery through Meta, end to end" do
    let(:user)     { create(:user) }
    let(:purpose)  { "contact_verification" }
    let(:sent)     { [] }

    before do
      stub_meta_sending_configuration
      allow(Messaging::Config).to receive(:raw).and_wrap_original do |original|
        original.call.deep_dup.tap { |raw| raw[:channels][:whatsapp][:adapter] = "meta_whatsapp" }
      end
    end

    def meta_transport
      lambda do |request|
        sent << JSON.parse(request.body)
        Messaging::Adapters::MetaWhatsapp::HttpResponse.new(
          code: 200, body: JSON.generate("messages" => [ { "id" => "wamid.E2E#{sent.size}" } ])
        )
      end
    end

    def issue
      Messaging::Adapters::MetaWhatsapp.with_transport(meta_transport) do
        perform_enqueued_jobs do
          Verification.issue(purpose: purpose, channel: nil, destination: phone, locale: "en", subject: user)
        end.record
      end
    end

    def challenge_for(handle) = Verification::Challenge.find_by!(public_id: handle.public_id)
    def verify(handle, code) = Verification.verify(public_id: handle.public_id, purpose: purpose, otp_code: code)
    def whatsapp_code = sent.last.dig("template", "components", 0, "parameters", 0, "text")

    it "marks the code delivered on Meta's delivered callback and never sends SMS" do
      handle = issue
      whatsapp = Messaging::Delivery.sole
      expect(whatsapp).to have_attributes(channel: "whatsapp", provider: "meta_whatsapp", provider_message_id: "wamid.E2E1")

      perform_enqueued_jobs do
        notify(meta_notification(statuses: [ meta_status("wamid.E2E1", "sent"), meta_status("wamid.E2E1", "delivered") ]))
      end

      expect(response).to have_http_status(:ok)
      expect(challenge_for(handle).delivery_state).to eq("delivered")
      expect(Messaging::Delivery.where(channel: "sms")).to be_empty
      expect(verify(handle, whatsapp_code)).to be_ok
    end

    it "never falls back while Meta reports only `sent`" do
      handle = issue
      perform_enqueued_jobs { notify(meta_notification(statuses: [ meta_status("wamid.E2E1", "sent") ])) }
      travel 1.hour
      expect(Messaging::Delivery.where(channel: "sms")).to be_empty
      expect(challenge_for(handle).delivery_channel).to eq("whatsapp")
    end

    it "on a late failure invalidates the WhatsApp code and sends a new code by SMS, once, without a resend" do
      handle = issue
      old_code = whatsapp_code
      whatsapp = Messaging::Delivery.sole
      failed = meta_notification(statuses: [ meta_status("wamid.E2E1", "failed", error_code: 131_026) ])

      perform_enqueued_jobs { notify(failed) }
      perform_enqueued_jobs { notify(failed) } # Meta retries the same notification

      expect(response).to have_http_status(:ok)
      sms = Messaging::Delivery.where(channel: "sms").sole
      expect(sms).to have_attributes(fallback_of_id: whatsapp.id, fallback_reason: "whatsapp_recipient")
      challenge = challenge_for(handle)
      expect(challenge).to have_attributes(delivery_channel: "sms", resends_count: 0, last_delivery_id: sms.id)
      expect(Messaging::ChannelState.for!("whatsapp").consecutive_failures).to eq(0)

      new_code = otp_code_sent_to(phone)
      expect(Verification::Codes.matches?(challenge, old_code)).to be(false) unless old_code == new_code
      expect(verify(handle, new_code)).to be_ok
    end

    it "ignores a failure Meta reports after the message was delivered" do
      handle = issue
      perform_enqueued_jobs do
        notify(meta_notification(statuses: [ meta_status("wamid.E2E1", "delivered") ]))
        notify(meta_notification(statuses: [ meta_status("wamid.E2E1", "failed", error_code: 131_026) ]))
      end
      expect(Messaging::Delivery.where(channel: "sms")).to be_empty
      expect(verify(handle, whatsapp_code)).to be_ok
    end
  end
end
