module OrganizationAccess
  module Identity
    # OTP feature flags (TQ-5, D1). Global defaults in config/otp.yml (all off);
    # per-business overrides in Business#settings["otp_flows"], written only by
    # .set! (under the business row lock, audited). A flow is enabled for a
    # business only when it is switched on AND at least one live Messaging
    # channel exists that the flow can use.
    module Flags
      # Phone sign-in on the API (docs/architecture/phone_otp_sign_in.md §7). Its
      # global default is the database switch (PhoneSignInSwitch), not
      # config/otp.yml, and it needs a live PHONE channel. While the switch is
      # OFF, or its row is missing, it is off for everybody, businesses with an
      # override on included (D4); an override can only switch one business off.
      PHONE_SIGN_IN = "phone_sign_in".freeze

      FLOWS = (%w[password_recovery account_activation registration contact_verification contact_change] +
               [ PHONE_SIGN_IN ]).freeze

      module_function

      def enabled?(flow, business:)
        flow = flow.to_s
        raise ArgumentError, "unknown OTP flow" unless FLOWS.include?(flow)
        return false if business.nil?

        # The switch is read only where phone codes could be sent at all.
        return phone_sign_in_ready? && switched_on?(flow, business) if flow == PHONE_SIGN_IN

        # M5: never without Active Record encryption (challenges store their
        # destination encrypted) and never without a live channel (D1).
        switched_on?(flow, business) && EncryptionReadiness.ready? && live_channels.any?
      end

      def switched_on?(flow, business)
        return phone_sign_in_on?(business, PhoneSignInSwitch.current) if flow.to_s == PHONE_SIGN_IN

        override = business.otp_flow_overrides[flow.to_s]
        override.nil? ? global(flow) : override == true
      end

      # "Effectively on" for one business, from a switch row the caller read
      # (and possibly locked). The global switch is the master: while it is OFF
      # (or its row is missing) phone sign-in is off for EVERY business,
      # whatever its override says. While it is ON, an override can only take
      # one business out (false); true or unset follows the switch. Owner
      # decision D4, 2026-12-24 (amends CG-011-D3; resolves SR-31: the global
      # OFF is an emergency stop).
      def phone_sign_in_on?(business, switch)
        return false unless switch&.enabled == true

        override = business.otp_flow_overrides[PHONE_SIGN_IN]
        override.nil? || override == true
      end

      # Whether new phone codes can be issued by this deployment.
      def phone_sign_in_ready?
        EncryptionReadiness.ready? && Messaging::PHONE_CHANNELS.any? { |channel| Messaging.live?(channel) }
      end

      # Whether the phone sign-in endpoints answer: a property of the
      # deployment, never of the number typed (§7.2).
      def phone_sign_in_offered?
        return false unless PhoneSignInOrigin.trusted && phone_sign_in_ready?

        # Only the global switch can offer it (D4): no override reaches past an
        # OFF or missing switch.
        PhoneSignInSwitch.current&.enabled == true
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

        overridden_on_somewhere?("account_activation")
      end

      def overridden_on_somewhere?(flow)
        Business.where("settings LIKE ?", "%#{flow}%").select(:id, :settings)
                .any? { |business| business.otp_flow_overrides[flow] == true }
      end

      # Channels a flow may offer for an identifier kind right now.
      def channels_for(kind)
        candidates = kind.to_sym == :email ? %w[email] : %w[whatsapp sms] # WhatsApp first (default channel)
        candidates.select { |channel| Messaging.live?(channel) && Messaging.available?(channel) }
      end

      def global(flow)
        return PhoneSignInSwitch.current&.enabled == true if flow.to_s == PHONE_SIGN_IN

        config.dig(:flows, flow.to_sym) == true
      end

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
