module OrganizationAccess
  module Identity
    # The operator's three operations on the global phone sign-in switch
    # (docs/architecture/phone_otp_sign_in.md §7.2, §8.6.3). The database
    # triggers advance the generation, revoke the sessions and write the event,
    # all in this transaction; the event names the operator and the reason.
    #
    # Disabling is the emergency stop for every business (owner decision D4,
    # 2026-12-24, resolving SR-31): sessions end, and no override can bring
    # phone sign-in back while the switch is OFF.
    class PhoneSignInGlobalSwitch
      LOCK_TIMEOUT = "5s".freeze # SR-32: never wait behind a stuck sign-in without limit

      class Refused < StandardError; end

      def initialize(operator:, reason:, actor_id: nil)
        raise ArgumentError, "OPERATOR is required" if operator.blank?
        raise ArgumentError, "REASON is required" if reason.blank?

        @operator = operator.to_s
        @reason   = reason.to_s
        @actor_id = actor_id.presence && Integer(actor_id)
      end

      def enable!
        raise Refused, "Active Record encryption is not configured (missing: #{EncryptionReadiness.missing.join(', ')})" unless EncryptionReadiness.ready?

        PhoneSignInDatabaseGuards.check!
        change { |switch| switch.update!(enabled: true) }
      end

      def disable! = change { |switch| switch.update!(enabled: false) }

      # Ends every phone session and code issued so far, of every business, and
      # leaves the switch as it was: disabling is what advances the generation.
      def end_all_sessions!
        change do |switch|
          was_enabled = switch.enabled
          switch.update!(enabled: true) unless was_enabled
          switch.update!(enabled: false)
          switch.update!(enabled: true) if was_enabled
        end
      end

      private

      def change
        PhoneSignInSwitch.transaction(requires_new: true) do
          connection = PhoneSignInSwitch.connection
          { "lock_timeout" => LOCK_TIMEOUT, "workpulse.operator" => @operator, "workpulse.change_reason" => @reason,
            "workpulse.actor_id" => @actor_id.to_s }.each do |name, value|
            connection.select_value("SELECT set_config(#{connection.quote(name)}, #{connection.quote(value)}, true)")
          end
          switch = PhoneSignInSwitch.lock.find_by(id: PhoneSignInSwitch::ROW_ID)
          raise Refused, "the switch row is missing: run the migrations" if switch.nil?

          yield switch
          switch.reload
        end
      end
    end
  end
end
