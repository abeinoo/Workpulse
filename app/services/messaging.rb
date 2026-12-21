# Provider-independent message delivery (Infrastructure; OTP P1,
# docs/architecture/otp_verification_architecture.md §4.2).
#
# Messaging knows channels, adapters, templates, budgets and failures — never
# what a message is for. Callers name a template, its variables and a free-form
# category ("which caps does this count towards"); Messaging renders the text
# from the locale files, hands it to the channel's adapter and records the
# attempt in messaging_deliveries WITHOUT the body or the plain destination.
#
# Guarantees:
#   * the rendered body exists only in memory and in the adapter call;
#   * adapter exceptions never escape — only their class name is recorded, so a
#     provider message quoting the body or the number never reaches a log,
#     error report or failed job;
#   * a disabled or tripped channel delivers nothing (:skipped), nor does an
#     enabled one whose adapter's transport is not configured
#     (:skipped, channel_unconfigured);
#   * an idempotency key is sent at most once: a repeated deliver with the same
#     key returns the recorded outcome without calling the provider again;
#   * a recipient-specific failure (e.g. the number is not on WhatsApp) never
#     counts towards the channel's circuit breaker; provider-wide ones do.
#
# Provider status callbacks (accepted → delivered / failed, later) arrive
# through Messaging::StatusCallbacks.
module Messaging
  CHANNELS       = %w[sms whatsapp email].freeze
  PHONE_CHANNELS = %w[sms whatsapp].freeze
  CATEGORY_FORMAT = /\A[a-z][a-z_]{1,39}\z/

  class UnknownChannel < ArgumentError; end

  # failure_kind (failed only): :recipient (definitive, this destination only),
  # :provider (definitive, the provider refused) or :transient (outcome
  # unknown or retryable). provider_message_id: the provider's id for an
  # accepted message. delivery_id: the messaging_deliveries row (set by deliver).
  FAILURE_KINDS = %w[recipient provider transient].freeze

  DeliveryResult = Data.define(:status, :retryable, :error_code, :failure_kind, :provider_message_id, :delivery_id) do
    def initialize(status:, retryable:, error_code:, failure_kind: nil, provider_message_id: nil, delivery_id: nil)
      failure_kind ||= (retryable ? :transient : :provider) if status == :failed
      super
    end

    def sent?    = status == :sent
    def failed?  = status == :failed
    def skipped? = status == :skipped

    # The provider gave a final "no" for this message: retrying the same
    # channel cannot succeed.
    def definitive_failure? = failed? && %i[recipient provider].include?(failure_kind&.to_sym)

    # Counts towards the channel's circuit breaker.
    def channel_failure? = failed? && failure_kind&.to_sym != :recipient
  end

  module_function

  # idempotency_key: one key per intended provider send (the caller derives it
  # from its own state); fallback_of_id / fallback_reason: the failed delivery
  # this send replaces on another channel, and why.
  def deliver(channel:, destination:, template:, category:, variables: {}, locale: I18n.default_locale, business_id: nil,
              idempotency_key: nil, fallback_of_id: nil, fallback_reason: nil)
    channel = channel.to_s
    config  = Config.channel(channel)
    raise ArgumentError, "invalid messaging category" unless category.to_s.match?(CATEGORY_FORMAT)

    if idempotency_key && (previous = Delivery.find_by(idempotency_key: idempotency_key))
      return previous.to_result
    end

    result =
      if !config.enabled?                                 then skipped(:channel_disabled)
      elsif !delivery_configured?(config)                 then skipped(:channel_unconfigured)
      elsif !Config.destination_allowed?(channel, destination) then skipped(:destination_not_allowed)
      elsif !CircuitBreaker.allow?(channel)               then skipped(:circuit_open)
      else  attempt(config, channel, destination, template, variables, locale, idempotency_key)
      end

    delivery = Delivery.record!(channel: channel, category: category, template: template, destination: destination,
                                provider: config.adapter_name, result: result, business_id: business_id,
                                idempotency_key: idempotency_key, fallback_of_id: fallback_of_id,
                                fallback_reason: fallback_reason)
    CircuitBreaker.record(channel, result) unless result.skipped? || (result.failed? && !result.channel_failure?)
    result.with(delivery_id: delivery.id)
  end

  # Live and not tripped: a caller may offer this channel right now. A channel
  # that is merely enabled (e.g. the Fake adapter in development) is never
  # available, so no flow can run on a non-live adapter (audit L12).
  def available?(channel)
    live?(channel) && CircuitBreaker.allow?(channel.to_s)
  end

  # Enabled, explicitly marked live and backed by an adapter that reaches a real
  # person (the Fake adapter is live only in the test environment).
  def live?(channel)
    Config.channel(channel.to_s).live?
  end

  # Whether a canonical destination may be sent to on this channel (country
  # allow-list for phone channels). Depends only on the destination itself.
  def deliverable?(channel, destination)
    Config.destination_allowed?(channel.to_s, destination)
  end

  # Delivery attempts (sent or failed) to a destination in a category since `since`.
  def recent_attempts(destination:, category:, since:)
    Delivery.attempts_to(destination_digest: destination_digest(destination), category: category, since: since)
  end

  # The one destination digest (HMAC-SHA256, app-secret-derived key). Callers
  # compare and count destinations through it; plain values are never stored.
  def destination_digest(value)
    OpenSSL::HMAC.hexdigest("SHA256", destination_key, value.to_s)
  end

  def attempt(config, channel, destination, template, variables, locale, idempotency_key)
    message = Templates.render(template: template, channel: channel, locale: locale, variables: variables)
    config.adapter.deliver(channel: channel, destination: destination, message: message, idempotency_key: idempotency_key)
  rescue Templates::Missing
    raise
  rescue StandardError => e
    DeliveryResult.new(status: :failed, retryable: true, failure_kind: :transient,
                       error_code: "exception:#{e.class.name}".first(120))
  end

  def skipped(code) = DeliveryResult.new(status: :skipped, retryable: false, error_code: code.to_s)

  # An adapter that can tell whether its transport is really configured (the
  # email adapter, F1) is skipped while it is not, so an enabled channel is
  # never handed to a default transport. Adapters without that check keep
  # their own handling.
  def delivery_configured?(config)
    adapter = config.adapter
    !adapter.respond_to?(:delivery_configured?) || adapter.delivery_configured?
  end

  def destination_key
    @destination_key ||= Rails.application.key_generator.generate_key("messaging/destination/v1", 32)
  end

  private_class_method :attempt, :skipped, :destination_key
end
