require "net/http"
require_relative "../../../../lib/development/whatsapp_delivery"

module Messaging
  module Adapters
    # Meta WhatsApp Cloud API, called directly (no BSP). Two parts:
    #
    # 1. Sending (deliver): an approved WhatsApp AUTHENTICATION template with a
    #    copy-code button. The one-time code is the template's body parameter
    #    and its URL-button parameter (Meta's documented request). Disabled by
    #    default: the adapter is live-capable only when every credential
    #    (messaging.meta_whatsapp.access_token / .phone_number_id) and the
    #    template configuration (config/messaging.yml providers.meta_whatsapp:
    #    api_version and, for EVERY application locale, an approved template
    #    name and Meta language code in templates.<template>.languages) are
    #    present. The template follows the message's locale (Arabic user → the
    #    Arabic template); the expiry under the code is fixed in the approved
    #    template (code_expiration_minutes), so Verification::Policy's WhatsApp
    #    validity must equal it.
    #    Nothing selects this adapter in config/messaging.yml — a channel uses
    #    it only after an operator changes `adapter`, `enabled` and `live` there
    #    following a delivery smoke test (decision CP-E).
    #
    # 2. Status callbacks (parse_status_callback, used by
    #    Messaging::StatusCallbacks.ingest from Webhooks::MetaWhatsappController):
    #    authenticates `X-Hub-Signature-256: sha256=<hex>` — HMAC-SHA256 of the
    #    RAW body keyed with the Meta App Secret — in constant time BEFORE the
    #    body is parsed. Meta signs no timestamp, so there is no replay window;
    #    replay safety comes from event idempotency: one event per
    #    (message id, status), recorded once (owner decision D3, 2026-12-17;
    #    docs/architecture/otp_channel_fallback.md §6).
    #
    # Secrets live only in Rails credentials (messaging.meta_whatsapp.*).
    # Nothing here logs, and no error code carries Meta's message text,
    # details, the destination or the code — only "meta:<numeric code>" or an
    # exception class name.
    module MetaWhatsapp
      PROVIDER         = "meta_whatsapp".freeze
      SIGNATURE_HEADER = "X-Hub-Signature-256".freeze
      SIGNATURE_FORMAT = /\Asha256=([0-9a-f]{64})\z/
      GRAPH_HOST       = "graph.facebook.com".freeze
      API_VERSION_FORMAT = /\Av\d{1,3}\.\d{1,2}\z/
      # Meta template language codes: "ar", "en_US", "fil", "zh_CN", ...
      LANGUAGE_FORMAT  = /\A[a-z]{2,3}(_[A-Z]{2})?\z/
      MAX_JSON_NESTING = 20

      # Meta status → messaging_delivery_events status. "sent" (accepted by
      # WhatsApp's servers, not yet on the phone) is the existing "accepted".
      STATUS_MAP = { "sent" => "accepted", "delivered" => "delivered", "read" => "read", "failed" => "failed" }.freeze

      # Meta error codes (WhatsApp Cloud API error-code reference, read
      # 2026-12-17) that concern only the recipient or this sender/recipient
      # pair — they never count towards the channel's circuit breaker:
      #   130403 business blocked the user · 131021 sender = recipient ·
      #   131026 undeliverable (not on WhatsApp, terms, old client) ·
      #   131047 24-hour window · 131049 per-user engagement limit ·
      #   131050 user stopped messages · 131056 pair rate limit ·
      #   131030 recipient not in a TEST number's allowed list (Meta-enforced)
      RECIPIENT_CODES = [ 130403, 131021, 131026, 131030, 131047, 131049, 131050, 131056 ].freeze
      # Temporary conditions Meta says to retry later:
      #   2 temporary downtime · 4 app call rate limit · 80007 account rate
      #   limit · 130429 throughput limit · 131000 unknown error ("try again") ·
      #   131016 service unavailable · 131057 maintenance mode · 133004 server
      #   unavailable
      TRANSIENT_CODES = [ 2, 4, 80_007, 130_429, 131_000, 131_016, 131_057, 133_004 ].freeze
      # Every other code (authentication, permissions, account integrity,
      # template, parameter, quality, payment, registration) or an unknown one
      # is provider-wide.

      OPEN_TIMEOUT  = 5
      READ_TIMEOUT  = 10
      WRITE_TIMEOUT = 10

      HttpResponse = Data.define(:code, :body)

      # Raised by the transport outside production (never reaches Meta).
      class NetworkRefused < StandardError; end

      class << self
        def provider_name = PROVIDER

        # Reaches a real person only once fully configured.
        def live_capable? = sending_configured?

        # Callbacks can be authenticated only with an App Secret.
        def status_callbacks? = app_secret.present?

        def deliver(channel:, destination:, message:, idempotency_key: nil)
          return failure(:provider, "meta:unsupported_channel") unless channel.to_s == "whatsapp"
          return failure(:provider, "meta:not_configured") unless sending_configured?
          # Development opt-in (lib/development/whatsapp_delivery.rb): a valid
          # canonical E.164 number, else refused before any network request.
          # Which numbers a Meta test account accepts is Meta's decision (131030).
          if Development::WhatsappDelivery.enabled? && !Development::WhatsappDelivery.valid_recipient?(destination)
            return failure(:recipient, "meta:invalid_destination")
          end

          template = template_for(message.template, message.locale)
          return failure(:provider, "meta:template_not_configured") unless template

          code = message.variables.to_h.with_indifferent_access[:code].to_s
          return failure(:provider, "meta:missing_code") if code.empty?

          interpret(transport.call(request_for(destination, template, code)))
        rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, Timeout::Error, SocketError,
               SystemCallError, OpenSSL::SSL::SSLError, IOError => e
          failure(:transient, "unreachable:#{e.class.name}")
        end

        # Authenticates first, then parses a Meta webhook notification into
        # StatusCallbacks::Event values. Incoming user messages, contacts and
        # other fields are acknowledged and dropped (decision D4): never
        # stored, never answered. A body that is authentic but not the expected
        # shape yields no events (Meta would otherwise retry it for days).
        def parse_status_callback(raw_body:, headers:)
          raise StatusCallbacks::InvalidSignature unless signature_valid?(raw_body.to_s, headers)

          payload = parse_json(raw_body.to_s)
          return [] unless payload.is_a?(Hash) && payload["object"] == "whatsapp_business_account"

          Array.wrap(payload["entry"]).flat_map do |entry|
            next [] unless entry.is_a?(Hash)

            Array.wrap(entry["changes"]).flat_map do |change|
              next [] unless change.is_a?(Hash) && change["field"] == "messages" && change["value"].is_a?(Hash)

              Array.wrap(change["value"]["statuses"]).filter_map { |status| event_for(status) }
            end
          end
        end

        # The GET subscription handshake (Webhooks::MetaWhatsappController).
        def webhook_verify_token_matches?(candidate)
          expected = webhook_verify_token.to_s
          return false if expected.empty? || candidate.to_s.empty?

          ActiveSupport::SecurityUtils.secure_compare(candidate.to_s, expected)
        end

        # Test hook: replace the HTTP transport (a callable taking a
        # Net::HTTPRequest and returning an HttpResponse) for the block.
        def with_transport(callable)
          previous = @transport
          @transport = callable
          yield
        ensure
          @transport = previous
        end

        # Read-only Graph API GET for the operator readiness report
        # (Messaging::WhatsappReadiness, REMOTE=yes). path: an id or "id/edge";
        # query: plain fields. Returns the parsed JSON object, or
        # { "error" => "meta:<code>" | "http_<status>" | "unreachable:<class>" } —
        # never Meta's message text, the token or a full number. Production only
        # (network_allowed?), like every other call.
        def graph_get(path, query = {})
          return { "error" => "meta:not_configured" } if access_token.blank? || api_version.blank?

          uri = URI::HTTPS.build(host: GRAPH_HOST, path: "/#{api_version}/#{path}", query: URI.encode_www_form(query))
          request = Net::HTTP::Get.new(uri)
          request["Authorization"] = "Bearer #{access_token}"
          response = transport.call(request)
          body = parse_json(response.body.to_s)
          return body if response.code.to_i.between?(200, 299) && body.is_a?(Hash)

          code = body.is_a?(Hash) ? body.dig("error", "code") : nil
          { "error" => code ? "meta:#{code.to_i}" : "http_#{response.code.to_i}" }
        rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, Timeout::Error, SocketError,
               SystemCallError, OpenSSL::SSL::SSLError, IOError, NetworkRefused => e
          { "error" => "unreachable:#{e.class.name.demodulize}" }
        end

        # Meta's facts about the configured access token (type, validity, expiry,
        # scopes) — the token itself is sent to Meta only, never returned.
        def access_token_facts = graph_get("debug_token", input_token: access_token.to_s)

        # Non-secret identifiers the readiness report compares (never printed whole).
        def configured_phone_number_id = phone_number_id.to_s
        def configured_business_account_id = credentials[:business_account_id].to_s

        # Sending is possible from this process at all: production, or
        # development explicitly opted in on development-only credentials
        # (lib/development/whatsapp_delivery.rb). Never test.
        def network_allowed? = Rails.env.production? || Development::WhatsappDelivery.network_allowed?

        # Test hook: a correctly signed header set for a raw body.
        def signed_headers(raw_body, secret: app_secret)
          { SIGNATURE_HEADER => "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', secret.to_s, raw_body.to_s)}" }
        end

        # The approved authentication template for a Messaging template in a
        # locale (an unknown or blank locale → the default locale): { name:,
        # language: }, or nil until both are configured. Each locale's entry in
        # templates.<template>.languages is either { name:, language: } (a
        # separate Meta template per language) or, the earlier form, a bare
        # language code that uses templates.<template>.name. The readiness
        # checks read the same answer (Deployment::WhatsappReadiness).
        def template_for(messaging_template, locale)
          entry = settings.dig(:templates, messaging_template.to_s.to_sym) || {}
          languages = entry[:languages].is_a?(Hash) ? entry[:languages].transform_keys(&:to_s) : {}
          value = languages[template_locale(locale)]
          value = value.transform_keys(&:to_sym) if value.is_a?(Hash)
          name = (value.is_a?(Hash) ? value[:name].presence || entry[:name] : entry[:name]).to_s
          language = (value.is_a?(Hash) ? value[:language] : value).to_s
          return nil if name.empty? || !language.match?(LANGUAGE_FORMAT)

          { name: name, language: language }
        end

        private

        # ── sending ───────────────────────────────────────────────────────

        def request_for(destination, template, code)
          uri = URI::HTTPS.build(host: GRAPH_HOST, path: "/#{api_version}/#{phone_number_id}/messages")
          request = Net::HTTP::Post.new(uri)
          request["Authorization"] = "Bearer #{access_token}"
          request["Content-Type"]  = "application/json"
          request.body = JSON.generate(
            messaging_product: "whatsapp",
            recipient_type: "individual",
            to: destination.to_s.delete_prefix("+"),
            type: "template",
            template: {
              name: template[:name],
              language: { code: template[:language] },
              components: [
                { type: "body", parameters: [ { type: "text", text: code } ] },
                { type: "button", sub_type: "url", index: "0", parameters: [ { type: "text", text: code } ] }
              ]
            }
          )
          request
        end

        def interpret(response)
          body = parse_json(response.body.to_s)
          if response.code.to_i.between?(200, 299)
            message_id = body.is_a?(Hash) ? Array.wrap(body["messages"]).first&.dig("id") : nil
            return failure(:transient, "meta:no_message_id") if message_id.blank?

            return DeliveryResult.new(status: :sent, retryable: false, error_code: nil, provider_message_id: message_id.to_s)
          end

          error_code = body.is_a?(Hash) ? body.dig("error", "code") : nil
          return failure(:transient, "meta:http_#{response.code.to_i}") if error_code.nil? && response.code.to_i >= 500

          failure(failure_kind_for(error_code), error_code.nil? ? "meta:http_#{response.code.to_i}" : "meta:#{error_code.to_i}")
        end

        def failure(kind, error_code)
          DeliveryResult.new(status: :failed, retryable: kind == :transient, failure_kind: kind, error_code: error_code)
        end

        def failure_kind_for(code)
          number = Integer(code, exception: false)
          return :recipient if RECIPIENT_CODES.include?(number)
          return :transient if TRANSIENT_CODES.include?(number)

          :provider
        end

        def transport
          @transport || method(:http_request)
        end

        # The only network call. Production only: config/credentials.yml.enc is
        # shared by every environment, so a development or test process holding
        # config/master.key reads the real Meta credentials too, and must still
        # never message a real person. No spec can reach Meta (specs use
        # with_transport). The one development exception is the explicit opt-in
        # (network_allowed?), and there every request but a GET must address a
        # valid E.164 recipient — checked here again, whoever built the request.
        def http_request(request)
          raise NetworkRefused, "Meta WhatsApp HTTP is allowed in production only" unless network_allowed?
          unless Rails.env.production? || request.is_a?(Net::HTTP::Get) || development_recipient_valid?(request)
            raise NetworkRefused, "Meta WhatsApp recipient is not a valid E.164 number"
          end

          Net::HTTP.start(request.uri.host, request.uri.port, use_ssl: true, open_timeout: OPEN_TIMEOUT,
                          read_timeout: READ_TIMEOUT, write_timeout: WRITE_TIMEOUT) do |http|
            response = http.request(request)
            HttpResponse.new(code: response.code.to_i, body: response.body.to_s)
          end
        end

        def development_recipient_valid?(request)
          body = parse_json(request.body.to_s)
          to = body.is_a?(Hash) ? body["to"].to_s : ""
          to.match?(/\A\d+\z/) && Development::WhatsappDelivery.valid_recipient?("+#{to}")
        end

        # ── status callbacks ──────────────────────────────────────────────

        def event_for(status)
          return nil unless status.is_a?(Hash)

          message_id = status["id"].to_s
          mapped     = STATUS_MAP[status["status"].to_s]
          return nil if message_id.empty? || mapped.nil?

          error = mapped == "failed" ? Array.wrap(status["errors"]).find { |e| e.is_a?(Hash) } : nil
          error_code = error && Integer(error["code"], exception: false)
          StatusCallbacks::Event.new(
            provider_event_id: "#{message_id}:#{status['status']}",
            provider_message_id: message_id,
            status: mapped,
            failure_kind: mapped == "failed" ? failure_kind_for(error_code).to_s : nil,
            error_code: mapped == "failed" ? (error_code ? "meta:#{error_code}" : "meta:unknown") : nil,
            occurred_at: occurred_at(status["timestamp"])
          )
        end

        def signature_valid?(raw_body, headers)
          secret = app_secret.to_s
          return false if secret.empty?

          match = SIGNATURE_FORMAT.match(header(headers, SIGNATURE_HEADER).to_s)
          return false unless match

          ActiveSupport::SecurityUtils.secure_compare(match[1], OpenSSL::HMAC.hexdigest("SHA256", secret, raw_body))
        end

        def occurred_at(value)
          seconds = Integer(value.to_s, exception: false)
          seconds&.positive? ? Time.zone.at(seconds) : nil
        end

        def parse_json(text)
          JSON.parse(text, max_nesting: MAX_JSON_NESTING)
        rescue JSON::ParserError, JSON::NestingError
          nil
        end

        def header(headers, name)
          headers = headers.to_h
          headers[name] || headers[name.downcase] || headers["HTTP_#{name.upcase.tr('-', '_')}"]
        end

        # ── configuration ─────────────────────────────────────────────────

        def sending_configured?
          access_token.present? && phone_number_id.to_s.match?(/\A\d{1,32}\z/) &&
            api_version.to_s.match?(API_VERSION_FORMAT) && template_configured?("verification_code")
        end

        # Complete only with a name and an approved language for EVERY
        # application locale, so no user ever gets another language silently.
        def template_configured?(messaging_template)
          I18n.available_locales.all? { |locale| template_for(messaging_template, locale).present? }
        end

        def template_locale(locale)
          value = locale.to_s
          I18n.available_locales.map(&:to_s).include?(value) ? value : I18n.default_locale.to_s
        end

        def api_version     = settings[:api_version].to_s
        def settings        = Messaging::Config.provider(PROVIDER)
        def credentials     = Rails.application.credentials.dig(:messaging, :meta_whatsapp) || {}
        def access_token    = credentials[:access_token]
        def phone_number_id = credentials[:phone_number_id]
        def app_secret      = credentials[:app_secret]
        def webhook_verify_token = credentials[:webhook_verify_token]
      end
    end
  end
end
