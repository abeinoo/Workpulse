module Messaging
  # Provider delivery-status callbacks (provider-neutral; OTP channel policy,
  # docs/architecture/otp_channel_fallback.md).
  #
  #   ingest(adapter_name:, raw_body:, headers:)
  #     1. the adapter authenticates the callback (signature over the raw body
  #        and a timestamp) BEFORE anything is parsed or stored — an invalid
  #        callback changes nothing and is answered :invalid_signature;
  #     2. each event is matched to its delivery by (provider, provider message
  #        id) and recorded once in messaging_delivery_events — a repeated
  #        callback (same provider event id) records nothing;
  #     3. a newly recorded provider-wide failure counts towards the channel's
  #        circuit breaker (a recipient-specific one never does);
  #     4. every event of a known delivery is handed to the subscribed
  #        listeners, duplicates included: listeners are idempotent, so a
  #        callback the provider retries after a listener error is safe and
  #        completes the work.
  #
  # Nothing here logs; listener errors are reported by class name only. The
  # HTTP endpoint that calls ingest is added together with an approved provider.
  module StatusCallbacks
    class InvalidSignature < StandardError; end
    class ListenerFailed < StandardError; end

    # What an adapter extracts from an authenticated callback.
    Event = Data.define(:provider_event_id, :provider_message_id, :status, :failure_kind, :error_code, :occurred_at)

    # What listeners receive (no destination, no body).
    Update = Data.define(:delivery_id, :channel, :category, :status, :failure_kind, :error_code, :duplicate) do
      def failed? = status == "failed"
      def delivered? = %w[delivered read].include?(status)
    end

    Outcome = Data.define(:status, :recorded, :duplicates, :unknown, :listener_errors) do
      def ok? = status == :ok
    end

    UNIQUE_INDEX = :index_messaging_delivery_events_on_provider_event

    @listeners = {}
    @mutex = Mutex.new

    module_function

    # Registers (or replaces, by name — safe across code reloads) a listener.
    def subscribe(name, callable)
      @mutex.synchronize { @listeners[name.to_s] = callable }
    end

    def unsubscribe(name)
      @mutex.synchronize { @listeners.delete(name.to_s) }
    end

    def listeners = @mutex.synchronize { @listeners.dup }

    def ingest(adapter_name:, raw_body:, headers:)
      adapter = Adapters.fetch(adapter_name)
      return outcome(:unsupported) unless adapter.respond_to?(:status_callbacks?) && adapter.status_callbacks?

      events = adapter.parse_status_callback(raw_body: raw_body.to_s, headers: headers || {})
      counts = { recorded: 0, duplicates: 0, unknown: 0, listener_errors: 0 }
      Array(events).each { |event| process(adapter_name.to_s, event, counts) }
      Outcome.new(status: :ok, **counts)
    rescue Adapters::Unknown
      outcome(:unsupported)
    rescue InvalidSignature
      outcome(:invalid_signature)
    end

    def process(provider, event, counts)
      unless valid?(event)
        counts[:unknown] += 1
        return
      end

      delivery = Delivery.find_by(provider: provider, provider_message_id: event.provider_message_id.to_s)
      if delivery.nil?
        counts[:unknown] += 1
        return
      end

      inserted = DeliveryEvent.insert_all(
        [ { delivery_id: delivery.id, provider: provider, provider_event_id: event.provider_event_id.to_s,
            status: event.status.to_s, failure_kind: event.failure_kind&.to_s,
            error_code: event.error_code&.to_s&.first(120), occurred_at: event.occurred_at || Time.current } ],
        unique_by: UNIQUE_INDEX, returning: [ :id ]
      )
      duplicate = inserted.rows.empty?
      counts[duplicate ? :duplicates : :recorded] += 1

      if !duplicate && event.status.to_s == "failed" && event.failure_kind.to_s != "recipient"
        CircuitBreaker.record(delivery.channel, DeliveryResult.new(status: :failed, retryable: false,
                                                                   error_code: event.error_code,
                                                                   failure_kind: event.failure_kind&.to_sym))
      end

      update = Update.new(delivery_id: delivery.id, channel: delivery.channel, category: delivery.category,
                          status: event.status.to_s, failure_kind: event.failure_kind&.to_s,
                          error_code: event.error_code&.to_s&.first(120), duplicate: duplicate)
      notify(update, counts)
    end

    def notify(update, counts)
      listeners.each do |name, callable|
        callable.call(update)
      rescue StandardError => e
        counts[:listener_errors] += 1
        Rails.error.report(ListenerFailed.new("status listener #{name} failed (#{e.class.name})"),
                           handled: true, severity: :error, context: { delivery_id: update.delivery_id })
      end
    end

    def valid?(event)
      event.is_a?(Event) && event.provider_event_id.present? && event.provider_message_id.present? &&
        DeliveryEvent::STATUSES.include?(event.status.to_s) &&
        (event.failure_kind.nil? || Messaging::FAILURE_KINDS.include?(event.failure_kind.to_s))
    end

    def outcome(status) = Outcome.new(status: status, recorded: 0, duplicates: 0, unknown: 0, listener_errors: 0)

    private_class_method :process, :notify, :valid?, :outcome
  end
end
