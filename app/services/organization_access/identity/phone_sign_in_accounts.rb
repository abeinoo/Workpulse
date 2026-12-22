module OrganizationAccess
  module Identity
    # Who may sign in with a phone number (docs/architecture/phone_otp_sign_in.md
    # §5): exactly one active account, in any business, holds the number, and
    # that account is eligible. Everything else — no account, an ineligible one,
    # two or more active holders of any kind — is simply "nobody" to the caller.
    #
    # Each candidate comes with its business and the global switch from ONE
    # statement, so the decision and the generations bound to the challenge
    # describe the same moment, and the work is the same for every number.
    #
    # Not AccountLookup / User.find_by_phone_login: those prefer one of several
    # equivalent stored numbers, which would pick an account.
    module PhoneSignInAccounts
      Candidate = Data.define(:user, :business, :switch) do
        def generations
          { feature_generation: switch.generation, business_generation: business.phone_session_generation,
            user_generation: user.phone_session_generation }
        end
      end

      BUSINESS_COLUMNS = %w[id active settings phone_country phone_session_generation].freeze
      SWITCH_COLUMNS   = %w[id enabled generation].freeze

      module_function

      # The one candidate who may sign in with this canonical number, or nil.
      def eligible_for(number)
        active = holders(number).select { |candidate| candidate.user.active? }
        active.first if active.one? && eligible?(active.first, number)
      end

      # Every account holding the number, in any stored form.
      def holders(number)
        phone    = Phonelib.parse(number)
        national = [ phone.national(false), phone.national_number, number.delete_prefix("+") ].compact_blank.uniq

        rows = scope.where(phone_number: PhoneNumber.stored_forms(number))
                    .or(scope.where(phone_number: national, businesses: { phone_country: phone.valid_countries }))
        rows.map { |row| candidate(row) }.select { |found| holds?(found, number) }
      end

      # One account's current state; a query for every id, nil included.
      def find(user_id)
        row = scope.where("users.id = ?", user_id.to_i).first
        row && candidate(row)
      end

      def eligible?(candidate, number)
        user, business = candidate.user, candidate.business
        user.active_for_authentication? && !user.pending_activation? && user.contact_recoverable?("phone_number") &&
          business.active? && Flags.phone_sign_in_ready? && Flags.phone_sign_in_on?(business, candidate.switch) &&
          Destination.canonical(user.phone_number, business: business) == number
      end

      def holds?(candidate, number)
        PhoneNumber.equivalent?(candidate.user.phone_number, number) ||
          Destination.canonical(candidate.user.phone_number, business: candidate.business) == number
      end

      def scope
        columns = BUSINESS_COLUMNS.map { |c| "businesses.#{c} AS business__#{c}" } +
                  SWITCH_COLUMNS.map { |c| "phone_sign_in_switch.#{c} AS switch__#{c}" }
        User.joins(:business).joins("LEFT JOIN phone_sign_in_switch ON phone_sign_in_switch.id = #{PhoneSignInSwitch::ROW_ID}")
            .select("users.*", *columns).order("users.id")
      end

      def candidate(row)
        business = Business.instantiate(part(row, "business", BUSINESS_COLUMNS))
        switch   = PhoneSignInSwitch.instantiate(part(row, "switch", SWITCH_COLUMNS)) if row["switch__id"]
        Candidate.new(user: row, business: business, switch: switch)
      end

      def part(row, prefix, columns) = columns.index_with { |column| row["#{prefix}__#{column}"] }

      private_class_method :scope, :candidate, :part, :holds?
    end
  end
end
