module OrganizationAccess
  module Identity
    # OTP feature flags (TQ-5, D1). Global defaults in config/otp.yml (all off);
    # per-business overrides in Business#settings["otp_flows"], written only by
    # .set! (under the business row lock, audited). A flow is enabled for a
    # business only when it is switched on AND at least one live Messaging
    # channel exists that the flow can use.
    module Flags
      # Phone sign-in on the API (docs/architecture/phone_otp_sign_in.md). This
      # release only knows its name, so that a stored business override survives
      # every write of the other flows. The flow is off for everybody, whatever
      # config or an override says, without a database read, and it cannot be
      # switched on (FlagChange).
      PHONE_SIGN_IN = "phone_sign_in".freeze

      FLOWS = (%w[password_recovery account_activation registration contact_verification contact_change] +
               [ PHONE_SIGN_IN ]).freeze

      module_function

      def enabled?(flow, business:)
        flow = flow.to_s
        raise ArgumentError, "unknown OTP flow" unless FLOWS.include?(flow)
        return false if business.nil?

        # M5: never without Active Record encryption (challenges store their
        # destination encrypted) and never without a live channel (D1).
        switched_on?(flow, business) && EncryptionReadiness.ready? && live_channels.any?
      end

      def switched_on?(flow, business)
        return false if flow.to_s == PHONE_SIGN_IN

        override = business.otp_flow_overrides[flow.to_s]
        override.nil? ? global(flow) : override == true
      end

      def live_channels = Messaging::CHANNELS.select { |channel| Messaging.live?(channel) }

      # Whether the anonymous sign-in and registration pages may offer account
      # activation: a live channel AND the activation flow switched on, globally
      # or for at least one business. A channel going live for another purpose
      # (email sign-in for 3asb, 2026-12-21) must not add the link to these
      # pages while activation itself is off.
      def activation_offered?
        return false if live_channels.empty?
        return true if global(:account_activation)

        Business.where("settings LIKE ?", "%account_activation%").select(:id, :settings)
                .any? { |business| business.otp_flow_overrides["account_activation"] == true }
      end

      # Channels a flow may offer for an identifier kind right now.
      def channels_for(kind)
        candidates = kind.to_sym == :email ? %w[email] : %w[whatsapp sms] # WhatsApp first (default channel)
        candidates.select { |channel| Messaging.live?(channel) && Messaging.available?(channel) }
      end

      def global(flow) = flow.to_s != PHONE_SIGN_IN && config.dig(:flows, flow.to_sym) == true

      def captcha_distinct_identifiers_per_ip = Integer(config.dig(:captcha, :distinct_identifiers_per_ip_per_hour))
      def captcha_starts_per_identifier = Integer(config.dig(:captcha, :starts_per_identifier_per_hour))
      def ip_requests_per_hour = Integer(config[:ip_requests_per_hour])

      def captcha_provider = config.dig(:captcha, :provider).presence

      # Explicit per-business rollout (value true / false, or nil to fall back
      # to the global default), audited with the acting owner.
      def set!(business:, flow:, value:, actor:)
        FlagChange.new.call(business: business, flow: flow, value: value, actor: actor)
      end

      def config
        @config ||= Rails.application.config_for(:otp).deep_symbolize_keys
      end
    end
  end
end
