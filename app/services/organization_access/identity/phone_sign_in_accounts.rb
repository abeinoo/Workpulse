module OrganizationAccess
  module Identity
    # Who may sign in with a phone number (docs/architecture/phone_otp_sign_in.md
    # §5): exactly one active account, in any business, holds the number, and
    # that account is eligible. Everything else — no account, an ineligible one,
    # two or more active holders of any kind — is simply "nobody" at start; what
    # it was is said only after a valid code (#outcome_for, §5.1).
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
      # Owner decision 2026-12-22 (§2.12): an unverified number signs in too, and
      # the sign-in makes it verified. Every stored trust state is accepted.
      CONTACT_STATES = %w[legacy verified unverified].freeze
      SWITCH_COLUMNS   = %w[id enabled generation].freeze

      module_function

      # The one candidate who may sign in with this canonical number, or nil.
      def eligible_for(number)
        found = holders(number)
        return rehearse(number) if found.empty?

        active = found.select { |candidate| candidate.user.active? }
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

      # After a valid code only (§5.1): what the PROVEN number leads to, as
      # [outcome, candidate]. Never picks one of several accounts.
      #   :eligible                   — the one eligible account;
      #   :no_account                 — no account holds the number (join / create);
      #   :account_inactive           — its one holder is deactivated;
      #   :account_pending_activation — its one active holder has no password yet;
      #   :account_unavailable        — several holders, or one not eligible
      #                                 (business inactive, phone sign-in off for it).
      def outcome_for(number)
        found = holders(number)
        return [ :no_account, nil ] if found.empty?

        active = found.select { |candidate| candidate.user.active? }
        return [ :account_unavailable, nil ] if active.size > 1
        return (found.one? ? [ :account_inactive, found.first ] : [ :account_unavailable, nil ]) if active.empty?

        candidate = active.first
        return [ :account_inactive, candidate ] unless candidate.user.active_for_authentication?
        return [ :account_pending_activation, candidate ] if candidate.user.pending_activation?

        [ eligible?(candidate, number) ? :eligible : :account_unavailable, candidate ]
      end

      # One account's current state; a query for every id, nil included.
      def find(user_id)
        row = scope.where("users.id = ?", user_id.to_i).first
        row && candidate(row)
      end

      def eligible?(candidate, number)
        user, business = candidate.user, candidate.business
        user.active_for_authentication? && !user.pending_activation? && CONTACT_STATES.include?(user.contact_status("phone_number")) &&
          business.active? && Flags.phone_sign_in_ready? && Flags.phone_sign_in_on?(business, candidate.switch) &&
          Destination.canonical(user.phone_number, business: business) == number
      end

      def holds?(candidate, number)
        PhoneNumber.equivalent?(candidate.user.phone_number, number) ||
          Destination.canonical(candidate.user.phone_number, business: candidate.business) == number
      end

      # §6.1 symmetric work (§15.3.2 measured the gap): a number no account
      # holds goes through the same per-candidate steps as a held one — a row
      # instantiated, its business and switch, holds? and the whole rule — on a
      # stand-in that exists only in memory. It is read-only, has no id, is
      # never saved, never returned and never sent anything: always nil.
      def rehearse(number)
        stand_in = candidate(User.instantiate(stand_in_row(number)).tap(&:readonly!))
        stand_in.user.active? && holds?(stand_in, number) && eligible?(stand_in, number)
        nil
      end

      # Every column the real statement selects, so the instantiation costs the same.
      def stand_in_row(number)
        @stand_in_template ||= User.column_names.index_with(nil).merge(
          "active" => true, "encrypted_password" => "stand-in", "phone_number_status" => "verified",
          "phone_session_generation" => 1,
          **BUSINESS_COLUMNS.to_h { |c| [ "business__#{c}", nil ] }, "business__id" => 0, "business__active" => true,
          "business__phone_session_generation" => 1,
          **SWITCH_COLUMNS.to_h { |c| [ "switch__#{c}", nil ] }, "switch__id" => PhoneSignInSwitch::ROW_ID,
          "switch__enabled" => true, "switch__generation" => 1
        ).freeze
        @stand_in_template.merge("id" => nil, "phone_number" => number)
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

      private_class_method :scope, :candidate, :part, :holds?, :rehearse, :stand_in_row
    end
  end
end
