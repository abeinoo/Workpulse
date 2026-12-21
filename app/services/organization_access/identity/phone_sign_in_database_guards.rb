module OrganizationAccess
  module Identity
    # Phone sign-in relies on database triggers to end sessions
    # (docs/architecture/phone_otp_sign_in.md §8.6.4). A database role that is a
    # superuser, or that owns the guarded tables, can disable those triggers, so
    # they protect nothing against it (R26, open).
    #
    # Until that is decided, production refuses to switch phone sign-in ON when
    # the application connects with such a role. Switching it off always works.
    module PhoneSignInDatabaseGuards
      class NotProtected < StandardError; end

      TABLES = %w[users businesses api_sessions verification_challenges phone_sign_in_switch phone_sign_in_switch_events
                  phone_session_generation_events user_phone_session_generation_events].freeze

      module_function

      def check!(env: Rails.env)
        return unless env.to_s == "production"

        reasons = bypasses
        return if reasons.empty?

        raise NotProtected, "phone sign-in cannot be switched on in production: the application's database role " \
                            "can switch its guards off (#{reasons.join('; ')}). See R26 in " \
                            "docs/architecture/phone_otp_security_review.md."
      end

      # Why the connected role could bypass the triggers; empty when it cannot.
      # Membership counts whether or not it is inherited: SET ROLE is enough.
      def bypasses(connection: ApplicationRecord.connection)
        reasons = []
        reasons << "it is, or can become, a superuser" if connection.select_value(<<~SQL.squish)
          SELECT 1 FROM pg_roles WHERE rolsuper AND pg_has_role(current_user, oid, 'MEMBER') LIMIT 1
        SQL
        names = TABLES.map { |table| connection.quote(table) }.join(", ")
        owned = connection.select_values(<<~SQL.squish)
          SELECT relname FROM pg_class
           WHERE relnamespace = 'public'::regnamespace AND relkind = 'r' AND relname IN (#{names})
             AND pg_has_role(current_user, relowner, 'MEMBER')
           ORDER BY relname
        SQL
        reasons << "it owns #{owned.join(', ')}" if owned.any?
        reasons
      end
    end
  end
end
