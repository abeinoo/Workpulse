module Messaging
  module Adapters
    # Development and test adapter. Keeps rendered messages in a bounded,
    # process-local, in-memory inbox that tests read. Nothing is printed,
    # logged, persisted or sent. Live-capable only in the test environment, so
    # no flow can be switched on in development or production with it.
    #
    # Like an asynchronous provider it answers "accepted" with a provider
    # message id, and it can produce signed status callbacks (signed_callback)
    # that Messaging::StatusCallbacks authenticates through
    # parse_status_callback. The signing key is derived from the application
    # secret and never configured anywhere: it is not a provider credential.
    module Fake
      Delivered = Data.define(:channel, :destination, :subject, :body, :template, :variables, :at,
                              :idempotency_key, :provider_message_id)
      MAX_INBOX = 200
      SIGNATURE_HEADER = "X-Fake-Signature".freeze
      TIMESTAMP_HEADER = "X-Fake-Timestamp".freeze
      TOLERANCE = 5.minutes

      @inbox    = []
      @failures = []
      @mutex    = Mutex.new

      class << self
        # Called with each accepted message. Set only by the end-to-end test
        # profile (config/initializers/e2e_profile.rb).
        attr_accessor :observer

        def provider_name = "fake"
        def live_capable? = Rails.env.test?
        def status_callbacks? = true

        def deliver(channel:, destination:, message:, idempotency_key: nil)
          @mutex.synchronize do
            if (failure = @failures.shift)
              return DeliveryResult.new(status: :failed, retryable: failure[:retryable], error_code: failure[:error_code],
                                        failure_kind: failure[:failure_kind])
            end

            message_id = "fake-#{SecureRandom.hex(10)}"
            @inbox << Delivered.new(channel: channel, destination: destination, subject: message.subject,
                                    body: message.body, template: message.template,
                                    variables: message.variables, at: Time.current,
                                    idempotency_key: idempotency_key, provider_message_id: message_id)
            @inbox.shift while @inbox.size > MAX_INBOX
            observer&.call(@inbox.last)
            DeliveryResult.new(status: :sent, retryable: false, error_code: nil, provider_message_id: message_id)
          end
        end

        # Authenticates first, then parses a callback body:
        #   {"events":[{"id":, "message_id":, "status":, "failure_kind":, "error_code":, "occurred_at":}]}
        def parse_status_callback(raw_body:, headers:)
          raise StatusCallbacks::InvalidSignature unless signature_valid?(raw_body, headers)

          payload = JSON.parse(raw_body)
          Array(payload["events"]).map do |e|
            StatusCallbacks::Event.new(provider_event_id: e["id"], provider_message_id: e["message_id"],
                                       status: e["status"], failure_kind: e["failure_kind"],
                                       error_code: e["error_code"], occurred_at: parse_time(e["occurred_at"]))
          end
        rescue JSON::ParserError
          raise StatusCallbacks::InvalidSignature
        end

        # Test hook: a signed callback for the given events (Array of Hashes).
        def signed_callback(events, timestamp: Time.current.to_i)
          body = JSON.generate({ events: events })
          { raw_body: body, headers: { TIMESTAMP_HEADER => timestamp.to_s, SIGNATURE_HEADER => sign(timestamp.to_s, body) } }
        end

        def inbox = @mutex.synchronize { @inbox.dup }

        def last_to(destination) = inbox.reverse.find { |m| m.destination == destination }

        # Test hook: the next `count` deliveries fail with this result.
        # failure_kind: :transient (default when retryable), :provider or :recipient.
        def fail_next!(count = 1, retryable: true, error_code: "timeout", failure_kind: nil)
          failure_kind ||= retryable ? :transient : :provider
          @mutex.synchronize do
            count.times { @failures << { retryable: retryable, error_code: error_code, failure_kind: failure_kind } }
          end
        end

        def clear!
          @mutex.synchronize do
            @inbox.clear
            @failures.clear
          end
        end

        private

        # HMAC-SHA256 over "<timestamp>.<raw body>" (hex), compared in constant
        # time; the timestamp must be within TOLERANCE (replay window).
        def signature_valid?(raw_body, headers)
          timestamp = header(headers, TIMESTAMP_HEADER).to_s
          signature = header(headers, SIGNATURE_HEADER).to_s
          return false unless timestamp.match?(/\A\d{1,12}\z/) && signature.match?(/\A[0-9a-f]{64}\z/)
          return false if (Time.current.to_i - timestamp.to_i).abs > TOLERANCE.to_i

          ActiveSupport::SecurityUtils.secure_compare(signature, sign(timestamp, raw_body.to_s))
        end

        def sign(timestamp, body)
          OpenSSL::HMAC.hexdigest("SHA256", signing_key, "#{timestamp}.#{body}")
        end

        def signing_key
          @signing_key ||= Rails.application.key_generator.generate_key("messaging/fake/status-callback/v1", 32)
        end

        def header(headers, name)
          headers[name] || headers[name.downcase] || headers["HTTP_#{name.upcase.tr('-', '_')}"]
        end

        def parse_time(value)
          value.present? ? Time.iso8601(value.to_s) : nil
        rescue ArgumentError
          nil
        end
      end
    end
  end
end
