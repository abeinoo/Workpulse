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
#   * a disabled or tripped channel delivers nothing (:skipped).
module Messaging
  CHANNELS       = %w[sms whatsapp email].freeze
  PHONE_CHANNELS = %w[sms whatsapp].freeze
  CATEGORY_FORMAT = /\A[a-z][a-z_]{1,39}\z/

  class UnknownChannel < ArgumentError; end

  DeliveryResult = Data.define(:status, :retryable, :error_code) do
    def sent?    = status == :sent
    def failed?  = status == :failed
    def skipped? = status == :skipped
  end

  module_function

  def deliver(channel:, destination:, template:, category:, variables: {}, locale: I18n.default_locale, business_id: nil)
    channel = channel.to_s
    config  = Config.channel(channel)
    raise ArgumentError, "invalid messaging category" unless category.to_s.match?(CATEGORY_FORMAT)

    result =
      if !config.enabled?                                 then skipped(:channel_disabled)
      elsif !Config.destination_allowed?(channel, destination) then skipped(:destination_not_allowed)
      elsif !CircuitBreaker.allow?(channel)               then skipped(:circuit_open)
      else  attempt(config, channel, destination, template, variables, locale)
      end

    Delivery.record!(channel: channel, category: category, template: template, destination: destination,
                     provider: config.adapter_name, result: result, business_id: business_id)
    CircuitBreaker.record(channel, result) unless result.skipped?
    result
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

  def attempt(config, channel, destination, template, variables, locale)
    message = Templates.render(template: template, channel: channel, locale: locale, variables: variables)
    config.adapter.deliver(channel: channel, destination: destination, message: message)
  rescue Templates::Missing
    raise
  rescue StandardError => e
    DeliveryResult.new(status: :failed, retryable: true, error_code: "exception:#{e.class.name}".first(120))
  end

  def skipped(code) = DeliveryResult.new(status: :skipped, retryable: false, error_code: code.to_s)

  def destination_key
    @destination_key ||= Rails.application.key_generator.generate_key("messaging/destination/v1", 32)
  end

  private_class_method :attempt, :skipped, :destination_key
end
