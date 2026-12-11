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

      # The stored contact kind a typed identifier matched on that account.
      def matched_kind(identifier) = identifier.to_s.include?("@") ? "email" : "phone_number"
    end
  end
end
