module OrganizationAccess
  module Identity
    # Resolves a typed login identifier to at most one account, exactly as
    # sign-in does (D-1 global identifiers): email case-insensitively, phone in
    # any equivalent format, an ambiguous phone resolving to nobody.
    module AccountLookup
      module_function

      def find(identifier)
        value = identifier.to_s.strip
        return nil if value.blank?

        if value.include?("@")
          User.find_by("LOWER(email) = ?", value.downcase)
        else
          User.find_by_phone_login(value)
        end
      end

      # True when more than one account holds a phone equivalent to `value`
      # (find's exact-form preference would pick one of them).
      def ambiguous_phone?(value)
        return false if value.to_s.include?("@")

        User.where(phone_number: PhoneNumber.stored_forms(value)).to_a
            .count { |user| PhoneNumber.equivalent?(user.phone_number, value) } > 1
      end

      # The stored contact kind a typed identifier matched on that account.
      def matched_kind(identifier) = identifier.to_s.include?("@") ? "email" : "phone_number"
    end
  end
end
