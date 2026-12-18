require "rails_helper"

RSpec.describe Messaging::Adapters::MetaWhatsapp do
  let(:message) { Messaging::Templates.render(template: "verification_code", channel: "whatsapp", locale: "en",
                                                 variables: { code: "482913", minutes: 5 }) }
  let(:requests) { [] }

  def respond_with(code, body)
    ->(request) { requests << request; described_class::HttpResponse.new(code: code, body: JSON.generate(body)) }
  end

  def deliver_with(transport, channel: "whatsapp", destination: "+201012345678", msg: message)
    described_class.with_transport(transport) do
      described_class.deliver(channel: channel, destination: destination, message: msg, idempotency_key: "k-1")
    end
  end

  describe "disabled by default" do
    it "is registered but selected by no channel, and is neither live-capable nor accepting callbacks" do
      expect(Messaging::Adapters.fetch("meta_whatsapp")).to eq(described_class)
      Messaging::CHANNELS.each { |channel| expect(Messaging::Config.channel(channel).adapter_name).not_to eq("meta_whatsapp") }
      expect(described_class.live_capable?).to be(false)
      expect(described_class.status_callbacks?).to be(false)
    end

    it "ships with every non-secret provider setting blank (no invented template, language or version)" do
      settings = Messaging::Config.provider("meta_whatsapp")
      expect(settings[:api_version]).to be_nil
      expect(settings.dig(:templates, :verification_code, :name)).to be_nil
      expect(settings.dig(:templates, :verification_code, :language)).to be_nil
    end

    it "refuses to send without configuration and never reaches the transport" do
      result = deliver_with(respond_with(200, {}))
      expect(result).to have_attributes(status: :failed, failure_kind: :provider, error_code: "meta:not_configured")
      expect(requests).to be_empty
    end

    it "stays not live-capable while the template name or language is missing" do
      stub_meta_sending_configuration(template_name: nil)
      expect(described_class.live_capable?).to be(false)
      stub_meta_sending_configuration(language: "")
      expect(described_class.live_capable?).to be(false)
    end

    it "stays not live-capable with a malformed API version or phone number id" do
      stub_meta_sending_configuration(api_version: "27")
      expect(described_class.live_capable?).to be(false)

      stub_meta_sending_configuration
      stub_meta_credentials(access_token: "t", phone_number_id: "../me", app_secret: "s")
      expect(described_class.live_capable?).to be(false)
    end

    it "refuses the real network in the test environment" do
      stub_meta_sending_configuration
      expect { described_class.deliver(channel: "whatsapp", destination: "+201012345678", message: message) }
        .to raise_error(RuntimeError, /disabled in the test environment/)
    end
  end

  describe "#deliver (configured, transport stubbed)" do
    before { stub_meta_sending_configuration }

    it "posts the authentication template with the code as body and copy-code button parameter" do
      result = deliver_with(respond_with(200, { "messages" => [ { "id" => "wamid.ABC" } ] }))

      expect(result).to have_attributes(status: :sent, provider_message_id: "wamid.ABC", error_code: nil)
      request = requests.sole
      expect(request.uri.to_s).to eq("https://graph.facebook.com/v27.0/100000000000001/messages")
      expect(request["Authorization"]).to eq("Bearer #{MetaWhatsappHelpers::META_TEST_ACCESS_TOKEN}")
      body = JSON.parse(request.body)
      expect(body).to include("messaging_product" => "whatsapp", "recipient_type" => "individual",
                              "to" => "201012345678", "type" => "template")
      expect(body["template"]).to eq(
        "name" => "test_auth_template", "language" => { "code" => "en" },
        "components" => [
          { "type" => "body", "parameters" => [ { "type" => "text", "text" => "482913" } ] },
          { "type" => "button", "sub_type" => "url", "index" => "0",
            "parameters" => [ { "type" => "text", "text" => "482913" } ] }
        ]
      )
    end

    it "classifies Meta errors by code, recording only the numeric code" do
      {
        131_026 => :recipient, 131_050 => :recipient, 130_403 => :recipient,
        130_429 => :transient, 131_000 => :transient, 133_004 => :transient,
        190 => :provider, 132_001 => :provider, 999_999 => :provider
      }.each do |code, kind|
        result = deliver_with(respond_with(400, { "error" => { "code" => code, "message" => "secret detail +201012345678",
                                                               "error_data" => { "details" => "482913" } } }))
        expect(result).to have_attributes(status: :failed, failure_kind: kind, error_code: "meta:#{code}"), "code #{code}"
        expect(result.retryable).to eq(kind == :transient)
      end
    end

    it "treats a 5xx without an error code, a 2xx without a message id and network errors as transient" do
      expect(deliver_with(respond_with(503, {}))).to have_attributes(failure_kind: :transient, error_code: "meta:http_503")
      expect(deliver_with(respond_with(200, {}))).to have_attributes(failure_kind: :transient, error_code: "meta:no_message_id")

      [ Net::OpenTimeout, Net::ReadTimeout, SocketError, Errno::ECONNREFUSED ].each do |error|
        result = deliver_with(->(_) { raise error })
        expect(result).to have_attributes(status: :failed, failure_kind: :transient, retryable: true)
        expect(result.error_code).to start_with("unreachable:")
      end
    end

    it "treats a 4xx without a parseable error as provider-wide" do
      transport = ->(_) { described_class::HttpResponse.new(code: 401, body: "<html>") }
      expect(deliver_with(transport)).to have_attributes(failure_kind: :provider, error_code: "meta:http_401")
    end

    it "refuses other channels, unconfigured templates and a missing code without calling Meta" do
      expect(deliver_with(respond_with(200, {}), channel: "sms").error_code).to eq("meta:unsupported_channel")
      other = Messaging::Templates::Message.new(template: "unknown_template", subject: nil, body: "x", variables: { code: "1" })
      expect(deliver_with(respond_with(200, {}), msg: other).error_code).to eq("meta:template_not_configured")
      no_code = Messaging::Templates::Message.new(template: "verification_code", subject: nil, body: "x", variables: {})
      expect(deliver_with(respond_with(200, {}), msg: no_code).error_code).to eq("meta:missing_code")
      expect(requests).to be_empty
    end
  end

  describe ".parse_status_callback" do
    before { stub_meta_callback_credentials }

    def parse(payload, signature: :valid)
      raw = payload.is_a?(String) ? payload : JSON.generate(payload)
      headers = case signature
      when :valid then { "X-Hub-Signature-256" => meta_signature(raw) }
      when nil then {}
      else { "X-Hub-Signature-256" => signature }
      end
      described_class.parse_status_callback(raw_body: raw, headers: headers)
    end

    it "maps sent/delivered/read/failed with idempotent event ids and Meta's timestamp" do
      at = Time.zone.local(2026, 12, 17, 10, 0, 0)
      events = parse(meta_notification(statuses: [
        meta_status("wamid.A", "sent", timestamp: at.to_i),
        meta_status("wamid.A", "delivered", timestamp: at.to_i + 1),
        meta_status("wamid.A", "read", timestamp: at.to_i + 2),
        meta_status("wamid.B", "failed", timestamp: at.to_i, error_code: 131_026)
      ]))

      expect(events.map { |e| [ e.provider_event_id, e.status, e.failure_kind, e.error_code ] }).to eq([
        [ "wamid.A:sent", "accepted", nil, nil ],
        [ "wamid.A:delivered", "delivered", nil, nil ],
        [ "wamid.A:read", "read", nil, nil ],
        [ "wamid.B:failed", "failed", "recipient", "meta:131026" ]
      ])
      expect(events.first.occurred_at).to eq(at)
    end

    it "classifies a failure without a code as provider-wide, never leaking Meta's message text" do
      status = meta_status("wamid.C", "failed").merge("errors" => [ { "message" => "+201012345678" } ])
      event = parse(meta_notification(statuses: [ status ])).sole
      expect(event).to have_attributes(failure_kind: "provider", error_code: "meta:unknown")
    end

    it "drops incoming messages, other fields, other objects and unknown statuses" do
      inbound = [ { "from" => "201012345678", "id" => "wamid.IN", "type" => "text", "text" => { "body" => "hello" } } ]
      expect(parse(meta_notification(messages: inbound))).to eq([])
      expect(parse(meta_notification(statuses: [ meta_status("wamid.A", "sent") ], field: "account_update"))).to eq([])
      expect(parse(meta_notification(statuses: [ meta_status("wamid.A", "sent") ], object: "page"))).to eq([])
      expect(parse(meta_notification(statuses: [ meta_status("wamid.A", "deleted") ]))).to eq([])
      expect(parse({ "object" => "whatsapp_business_account", "entry" => "x" })).to eq([])
      expect(parse([ 1, 2 ])).to eq([])
    end

    it "yields nothing for an authentic but malformed or too deeply nested body" do
      expect(parse("{not json")).to eq([])
      expect(parse(("[" * 50) + ("]" * 50))).to eq([])
    end

    it "rejects a missing, malformed, wrong-secret or tampered signature before parsing" do
      body = JSON.generate(meta_notification(statuses: [ meta_status("wamid.A", "delivered") ]))
      [
        nil, "", "sha256=", "sha1=#{'0' * 40}", "SHA256=#{OpenSSL::HMAC.hexdigest('SHA256', MetaWhatsappHelpers::META_TEST_SECRET, body).upcase}",
        meta_signature(body, secret: "another-secret"), meta_signature(body.sub("delivered", "read")),
        "#{meta_signature(body)} "
      ].each do |signature|
        expect { parse(body, signature: signature) }.to raise_error(Messaging::StatusCallbacks::InvalidSignature), signature.inspect
      end
      expect { parse("{not json", signature: "sha256=#{'0' * 64}") }.to raise_error(Messaging::StatusCallbacks::InvalidSignature)
    end

    it "accepts Rack-style header names" do
      body = JSON.generate(meta_notification(statuses: [ meta_status("wamid.A", "read") ]))
      events = described_class.parse_status_callback(raw_body: body, headers: { "HTTP_X_HUB_SIGNATURE_256" => meta_signature(body) })
      expect(events.size).to eq(1)
    end

    it "rejects every signature when no App Secret is configured" do
      stub_meta_credentials(webhook_verify_token: "x")
      body = "{}"
      expect { parse(body, signature: "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', '', body)}") }
        .to raise_error(Messaging::StatusCallbacks::InvalidSignature)
    end
  end

  describe ".webhook_verify_token_matches?" do
    it "compares against the configured token and refuses when either side is blank" do
      expect(described_class.webhook_verify_token_matches?("anything")).to be(false)

      stub_meta_callback_credentials
      expect(described_class.webhook_verify_token_matches?(MetaWhatsappHelpers::META_TEST_VERIFY_TOKEN)).to be(true)
      expect(described_class.webhook_verify_token_matches?("wrong")).to be(false)
      expect(described_class.webhook_verify_token_matches?("")).to be(false)
      expect(described_class.webhook_verify_token_matches?(nil)).to be(false)
    end
  end
end
