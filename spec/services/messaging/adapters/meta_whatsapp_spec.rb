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
    # No messaging.meta_whatsapp credentials at all, whatever the developer's
    # local encrypted credentials hold. Examples that need a configuration
    # re-stub it themselves.
    before { stub_meta_credentials }

    it "is registered but selected by no channel, and is neither live-capable nor accepting callbacks" do
      expect(Messaging::Adapters.fetch("meta_whatsapp")).to eq(described_class)
      Messaging::CHANNELS.each { |channel| expect(Messaging::Config.channel(channel).adapter_name).not_to eq("meta_whatsapp") }
      expect(described_class.live_capable?).to be(false)
      expect(described_class.status_callbacks?).to be(false)
    end

    it "ships the approved template of each language but no API version, so it cannot send" do
      settings = Messaging::Config.provider("meta_whatsapp")
      expect(settings[:api_version]).to be_nil
      expect(settings.dig(:templates, :verification_code)).to eq(
        languages: { en: { name: "workpulse_login_otp", language: "en" },
                     ar: { name: "workpulse_ar_login_otp", language: "ar" } }
      )
      expect(described_class.template_for("verification_code", "ar")).to eq(name: "workpulse_ar_login_otp", language: "ar")
      expect(described_class.template_for("verification_code", "en")).to eq(name: "workpulse_login_otp", language: "en")
      expect(described_class.live_capable?).to be(false)
    end

    it "refuses to send without configuration and never reaches the transport" do
      result = deliver_with(respond_with(200, {}))
      expect(result).to have_attributes(status: :failed, failure_kind: :provider, error_code: "meta:not_configured")
      expect(requests).to be_empty
    end

    it "accepts callbacks with only an App Secret, independently of sending, which stays off" do
      stub_meta_credentials(app_secret: MetaWhatsappHelpers::META_TEST_SECRET)
      expect(described_class.status_callbacks?).to be(true)
      expect(described_class.live_capable?).to be(false)
    end

    it "stays not live-capable while the template name or any locale's language is missing or malformed" do
      stub_meta_sending_configuration(template_name: nil)
      expect(described_class.live_capable?).to be(false)
      stub_meta_sending_configuration(languages: nil)
      expect(described_class.live_capable?).to be(false)
      stub_meta_sending_configuration(languages: "en_US")
      expect(described_class.live_capable?).to be(false)
      stub_meta_sending_configuration(languages: { en: "en_US" })
      expect(described_class.live_capable?).to be(false)
      stub_meta_sending_configuration(languages: { en: "en_US", ar: "" })
      expect(described_class.live_capable?).to be(false)
      stub_meta_sending_configuration(languages: { en: "English (US)", ar: "ar" })
      expect(described_class.live_capable?).to be(false)
      # One template per locale: each needs its own name (or the shared one) and a language.
      stub_meta_sending_configuration(template_name: nil, languages: { en: { name: "a_en", language: "en" },
                                                                       ar: { language: "ar" } })
      expect(described_class.live_capable?).to be(false)
      stub_meta_sending_configuration(template_name: nil, languages: { en: { name: "a_en", language: "en" },
                                                                       ar: { name: "a_ar" } })
      expect(described_class.live_capable?).to be(false)
      stub_meta_sending_configuration(template_name: nil, languages: { en: { name: "a_en", language: "en" },
                                                                       ar: { name: "a_ar", language: "ar" } })
      expect(described_class.live_capable?).to be(true)
      stub_meta_sending_configuration
      expect(described_class.live_capable?).to be(true)
    end

    it "stays not live-capable with a malformed API version or phone number id" do
      stub_meta_sending_configuration(api_version: "27")
      expect(described_class.live_capable?).to be(false)

      stub_meta_sending_configuration
      stub_meta_credentials(access_token: "t", phone_number_id: "../me", app_secret: "s")
      expect(described_class.live_capable?).to be(false)
    end

    it "refuses the real network outside production (test and development read the same credentials file)" do
      stub_meta_sending_configuration
      expect(described_class.network_allowed?).to be(false)
      expect { described_class.deliver(channel: "whatsapp", destination: "+201012345678", message: message) }
        .to raise_error(described_class::NetworkRefused, /production only/)

      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("development"))
      expect(described_class.network_allowed?).to be(false)
      expect { described_class.deliver(channel: "whatsapp", destination: "+201012345678", message: message) }
        .to raise_error(described_class::NetworkRefused)
    end

    it "records a refused send as a transient exception through Messaging, never as a real attempt" do
      stub_meta_sending_configuration
      expect(Messaging.send(:attempt, Messaging::Config.channel("whatsapp").with(adapter_name: "meta_whatsapp"), "whatsapp",
                            "+201012345678", "verification_code", { code: "482913", minutes: 10 }, "en", "k-2"))
        .to have_attributes(status: :failed, failure_kind: :transient,
                            error_code: "exception:Messaging::Adapters::MetaWhatsapp::NetworkRefused")
    end
  end

  # lib/development/whatsapp_delivery.rb: a local end-to-end test against a
  # Meta test number. Net::HTTP is stubbed: no spec reaches Meta.
  describe "development opt-in (DEVELOPMENT_WHATSAPP_DELIVERY=meta)" do
    let(:development) { ActiveSupport::EnvironmentInquirer.new("development") }
    let(:fake_http) { instance_double(Net::HTTP) }

    def opt_in(delivery: "meta")
      stub_const("ENV", ENV.to_h.merge("DEVELOPMENT_WHATSAPP_DELIVERY" => delivery))
    end

    def allow_net_http(code: "200", body: { "messages" => [ { "id" => "wamid.DEV" } ] })
      allow(Net::HTTP).to receive(:start).and_yield(fake_http)
      allow(fake_http).to receive(:request) do |request|
        requests << request
        instance_double(Net::HTTPResponse, code: code, body: JSON.generate(body))
      end
    end

    before do
      stub_meta_sending_configuration
      allow(Rails).to receive(:env).and_return(development)
      allow(Development::WhatsappDelivery).to receive(:development_credentials?).and_return(true)
    end

    it "stays refused in development without the opt-in" do
      expect(Net::HTTP).not_to receive(:start)
      expect(described_class.network_allowed?).to be(false)
      expect { described_class.deliver(channel: "whatsapp", destination: "+201012345678", message: message) }
        .to raise_error(described_class::NetworkRefused, /production only/)
    end

    it "sends to any valid E.164 number through the real transport, with no local allow-list" do
      opt_in
      allow_net_http

      %w[+201012345678 +966501234567 +14155552671].each do |destination|
        result = described_class.deliver(channel: "whatsapp", destination: destination, message: message)
        expect(result).to have_attributes(status: :sent, provider_message_id: "wamid.DEV")
      end
      expect(requests.map { |r| JSON.parse(r.body)["to"] }).to eq(%w[201012345678 966501234567 14155552671])
    end

    it "refuses an invalid number before any network request" do
      opt_in
      expect(Net::HTTP).not_to receive(:start)

      [ "201012345678", "+20 101 234 5678", "+2001012345678", "+20101234", "" ].each do |destination|
        result = described_class.deliver(channel: "whatsapp", destination: destination, message: message)
        expect(result).to have_attributes(status: :failed, failure_kind: :recipient, error_code: "meta:invalid_destination")
      end
    end

    it "re-checks the recipient at the transport, whoever built the request (only GETs pass without one)" do
      opt_in
      expect(Net::HTTP).not_to receive(:start)

      post = Net::HTTP::Post.new(URI("https://graph.facebook.com/v27.0/100000000000001/messages"))
      [ JSON.generate("to" => "2001012345678"), JSON.generate("to" => "+201012345678"), JSON.generate({}), "not json" ].each do |body|
        post.body = body
        expect { described_class.send(:http_request, post) }
          .to raise_error(described_class::NetworkRefused, /not a valid E\.164 number/)
      end
    end

    it "leaves Meta's test-recipient restriction authoritative: 131030 is a recipient failure, recorded safely" do
      opt_in
      allow_net_http(code: "400", body: { "error" => { "code" => 131_030, "type" => "OAuthException",
                                                      "message" => "(#131030) Recipient phone number not in allowed list +201012345678",
                                                      "error_data" => { "details" => "Recipient +201012345678 482913" },
                                                      "fbtrace_id" => "AbCdEf" } })

      result = described_class.deliver(channel: "whatsapp", destination: "+201012345678", message: message)

      expect(result).to have_attributes(status: :failed, failure_kind: :recipient, error_code: "meta:131030",
                                        provider_message_id: nil)
      recorded = result.to_h.values.map(&:to_s).join(" ")
      expect(recorded).not_to include("201012345678")
      expect(recorded).not_to include("482913")
      expect(recorded).not_to include(MetaWhatsappHelpers::META_TEST_ACCESS_TOKEN)
      expect(recorded).not_to include("allowed list")
    end

    it "allows read-only GETs once opted in" do
      opt_in
      allow_net_http

      described_class.graph_get("100000000000001", fields: "id")

      expect(requests.sole).to be_a(Net::HTTP::Get)
    end

    it "refuses the shared credentials file even when opted in" do
      opt_in
      allow(Development::WhatsappDelivery).to receive(:development_credentials?).and_call_original
      expect(Net::HTTP).not_to receive(:start)

      expect { described_class.network_allowed? }
        .to raise_error(Development::WhatsappDelivery::ConfigurationError, %r{config/credentials/development\.yml\.enc})
    end

    it "ignores the opt-in entirely in test and production (production keeps its own rule)" do
      opt_in
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("test"))
      expect(described_class.network_allowed?).to be(false)

      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("production"))
      expect(Development::WhatsappDelivery.enabled?).to be(false)
      expect(Development::WhatsappDelivery.allowed_countries).to eq([])
      allow_net_http
      expect(described_class.network_allowed?).to be(true)
      expect(described_class.deliver(channel: "whatsapp", destination: "+201098765432", message: message))
        .to have_attributes(status: :sent)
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
        "name" => "test_auth_template", "language" => { "code" => "en_US" },
        "components" => [
          { "type" => "body", "parameters" => [ { "type" => "text", "text" => "482913" } ] },
          { "type" => "button", "sub_type" => "url", "index" => "0",
            "parameters" => [ { "type" => "text", "text" => "482913" } ] }
        ]
      )
    end

    it "classifies Meta errors by code, recording only the numeric code" do
      {
        131_026 => :recipient, 131_050 => :recipient, 130_403 => :recipient, 131_030 => :recipient,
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

  describe "#deliver in both approved languages (transport stubbed)" do
    # The shape of config/messaging.yml: a separate approved template per locale.
    before do
      stub_meta_sending_configuration(template_name: nil, languages: {
                                        en: { name: "workpulse_login_otp", language: "en" },
                                        ar: { name: "workpulse_ar_login_otp", language: "ar" }
                                      })
    end

    def sent_template(locale)
      msg = Messaging::Templates.render(template: "verification_code", channel: "whatsapp", locale: locale,
                                        variables: { code: "482913", minutes: 10 })
      result = deliver_with(respond_with(200, { "messages" => [ { "id" => "wamid.#{locale}" } ] }), msg: msg)
      expect(result).to have_attributes(status: :sent, provider_message_id: "wamid.#{locale}")
      JSON.parse(requests.last.body)["template"]
    end

    # Meta's documented send request for a copy-code AUTHENTICATION template:
    # the code once as the body parameter and once as the URL-button parameter.
    def copy_code_components(code)
      [
        { "type" => "body", "parameters" => [ { "type" => "text", "text" => code } ] },
        { "type" => "button", "sub_type" => "url", "index" => "0", "parameters" => [ { "type" => "text", "text" => code } ] }
      ]
    end

    it "sends the Arabic template in Arabic to an Arabic-locale user" do
      expect(sent_template("ar")).to eq("name" => "workpulse_ar_login_otp", "language" => { "code" => "ar" },
                                        "components" => copy_code_components("482913"))
    end

    it "sends the English template in English to an English-locale user" do
      expect(sent_template("en")).to eq("name" => "workpulse_login_otp", "language" => { "code" => "en" },
                                        "components" => copy_code_components("482913"))
    end

    it "still accepts the earlier form: one shared name and a language code per locale" do
      stub_meta_sending_configuration(template_name: "workpulse_verification_code")
      expect(sent_template("ar")).to include("name" => "workpulse_verification_code", "language" => { "code" => "ar" })
      expect(sent_template("en")).to include("name" => "workpulse_verification_code", "language" => { "code" => "en_US" })
    end

    it "uses the default locale's template for an unknown or missing locale" do
      expect(sent_template("fr")).to include("name" => "workpulse_login_otp", "language" => { "code" => "en" })

      hand_built = Messaging::Templates::Message.new(template: "verification_code", subject: nil, body: "x",
                                                     variables: { code: "482913" })
      deliver_with(respond_with(200, { "messages" => [ { "id" => "wamid.x" } ] }), msg: hand_built)
      expect(JSON.parse(requests.last.body).dig("template", "language", "code")).to eq("en")
    end

    it "never sends the expiry: it is fixed in the approved template, which the policy matches" do
      template = sent_template("ar")
      expect(template.to_s).not_to include("10")
      expect(Verification::Policy.validity("whatsapp")).to eq(10.minutes)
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
      stub_meta_credentials
      expect(described_class.webhook_verify_token_matches?("anything")).to be(false)

      stub_meta_callback_credentials
      expect(described_class.webhook_verify_token_matches?(MetaWhatsappHelpers::META_TEST_VERIFY_TOKEN)).to be(true)
      expect(described_class.webhook_verify_token_matches?("wrong")).to be(false)
      expect(described_class.webhook_verify_token_matches?("")).to be(false)
      expect(described_class.webhook_verify_token_matches?(nil)).to be(false)
    end
  end
  describe ".graph_get (read-only, operator readiness report)" do
    before { stub_meta_sending_configuration }

    it "GETs the versioned Graph API with the bearer token and returns the parsed object" do
      result = described_class.with_transport(respond_with(200, { "data" => [ { "id" => "1" } ] })) do
        described_class.graph_get("200000000000002/phone_numbers", fields: "id,status")
      end

      expect(result).to eq("data" => [ { "id" => "1" } ])
      request = requests.sole
      expect(request).to be_a(Net::HTTP::Get)
      expect(request.uri.to_s).to eq("https://graph.facebook.com/v27.0/200000000000002/phone_numbers?fields=id%2Cstatus")
      expect(request["Authorization"]).to eq("Bearer #{MetaWhatsappHelpers::META_TEST_ACCESS_TOKEN}")
    end

    it "answers only a numeric error code, never Meta's message text" do
      body = { "error" => { "code" => 100, "message" => "Object with ID '123' does not exist +201012345678" } }
      result = described_class.with_transport(respond_with(400, body)) { described_class.graph_get("123") }

      expect(result).to eq("error" => "meta:100")
      expect(described_class.with_transport(->(_) { described_class::HttpResponse.new(code: 502, body: "<html>") }) do
        described_class.graph_get("123")
      end).to eq("error" => "http_502")
    end

    it "is refused outside production and without configuration, never reaching the network" do
      expect(described_class.graph_get("123")).to eq("error" => "unreachable:NetworkRefused")

      stub_meta_credentials
      expect(described_class.graph_get("123")).to eq("error" => "meta:not_configured")
    end

    it "debugs the configured token without returning it" do
      result = described_class.with_transport(respond_with(200, { "data" => { "is_valid" => true } })) do
        described_class.access_token_facts
      end

      expect(result).to eq("data" => { "is_valid" => true })
      expect(requests.sole.uri.path).to eq("/v27.0/debug_token")
      expect(result.to_s).not_to include(MetaWhatsappHelpers::META_TEST_ACCESS_TOKEN)
    end
  end
end
