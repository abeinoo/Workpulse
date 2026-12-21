module Messaging
  # Channel configuration (config/messaging.yml). Secrets never live there:
  # provider adapters read Rails.application.credentials.messaging.<provider>.
  module Config
    Channel = Data.define(:name, :adapter_name, :enabled, :live_flag, :daily_budget, :failure_threshold,
                          :failure_cooldown_seconds, :allowed_countries, :sender) do
      def enabled? = enabled == true
      def adapter  = Adapters.fetch(adapter_name)

      # Live = enabled, explicitly marked live by an operator after a delivery
      # smoke test, backed by a live-capable adapter, and (phone channels) with
      # a non-empty country allow-list against SMS pumping.
      def live?
        enabled? && live_flag == true && adapter.live_capable? &&
          (Messaging::PHONE_CHANNELS.exclude?(name) || allowed_countries.any?)
      end
    end

    # config/messaging.yml breaks an invariant; raised at load and at boot.
    class Invalid < StandardError; end

    module_function

    def channel(name)
      raise UnknownChannel, "unknown messaging channel" unless Messaging::CHANNELS.include?(name.to_s)

      settings = raw.dig(:channels, name.to_sym) || {}
      Channel.new(
        name:                     name.to_s,
        adapter_name:             settings.fetch(:adapter, "fake").to_s,
        enabled:                  settings[:enabled] == true,
        live_flag:                settings[:live] == true,
        daily_budget:             Integer(settings.fetch(:daily_budget, 0)),
        failure_threshold:        Integer(settings.fetch(:failure_threshold, 5)),
        failure_cooldown_seconds: Integer(settings.fetch(:failure_cooldown_seconds, 300)),
        allowed_countries:        countries_in(raw, name),
        sender:                   settings[:sender]
      )
    end

    # Non-secret provider settings (config/messaging.yml providers.<name>),
    # e.g. the Meta WhatsApp API version and approved template names. Empty
    # when not configured. Secrets are never here (Rails credentials).
    def provider(name)
      raw.dig(:providers, name.to_s.to_sym) || {}
    end

    # Phone channels: E.164 destinations whose country is on the channel's
    # allow-list (an empty list allows any country but keeps the channel from
    # being live). Email: a syntactically valid address.
    def destination_allowed?(name, destination)
      value = destination.to_s
      if Messaging::PHONE_CHANNELS.include?(name)
        return false unless value.match?(/\A\+[1-9]\d{6,14}\z/)

        countries = channel(name).allowed_countries
        countries.empty? || countries.include?(Phonelib.parse(value).country.to_s)
      else
        value.match?(URI::MailTo::EMAIL_REGEXP)
      end
    end

    # M-1 (security audit 2026-12-21; owner decision): the phone channels share
    # ONE country allow-list. With different lists, a destination allowed on
    # one phone channel but not the other sends a real anonymous challenge
    # (activation, recovery) through an extra availability check — a
    # circuit-breaker transaction — that a decoy never makes: a timing and
    # outcome difference that would tell a real account from an unknown one.
    # Compared as sets (order and repeats do not matter), after the same
    # normalization the channels use. An empty (or missing) list keeps its
    # meaning: any country, but the channel cannot be live. Nothing is copied
    # or repaired: a mismatch is refused.
    def validate!(settings)
      lists = Messaging::PHONE_CHANNELS.to_h { |name| [ name, countries_in(settings, name).uniq.sort ] }
      return true if lists.values.uniq.size == 1

      detail = lists.map { |name, countries| "#{name}: #{countries.inspect}" }.join(", ")
      raise Invalid, "config/messaging.yml: channels.#{Messaging::PHONE_CHANNELS.join(' and channels.')} " \
                     "must have identical allowed_countries (#{detail})"
    end

    # A channel's allow-list as the channels use it (ISO codes, upper-cased).
    def countries_in(settings, name)
      Array(settings.dig(:channels, name.to_sym, :allowed_countries)).map { |c| c.to_s.upcase }
    end

    # Loaded once, validated before first use: an invalid file is never used.
    def raw
      @raw ||= Rails.application.config_for(:messaging).deep_symbolize_keys.tap { |settings| validate!(settings) }
    end

    # Test hook: forget the loaded configuration (specs that override it).
    def reload!
      @raw = nil
    end
  end
end
