module OrganizationAccess
  module Identity
    # The only writer of a "verified" contact state (TQ-1, D2): after a
    # successful one-time code on that exact value. Callers hold the user row
    # lock and consume the proof in the same transaction.
    module ContactTrust
      module_function

      def mark_verified!(user, kind, at: Time.current)
        kind = kind.to_s
        raise ArgumentError, "unknown contact kind" unless User::CONTACT_KINDS.include?(kind)
        raise ArgumentError, "blank contact" if user.public_send(kind).blank?

        user.update_columns("#{kind}_status" => "verified", "#{kind}_verified_at" => at, "updated_at" => at)
      end

      # Which stored contact (if any) a canonical destination belongs to.
      def kind_for(user, canonical_destination)
        User::CONTACT_KINDS.find do |kind|
          value = user.public_send(kind)
          value.present? && Destination.canonical(value, business: user.business) == canonical_destination
        end
      end

      def contact_kind_for_channel(channel) = Verification.kind_of(channel) == :email ? "email" : "phone_number"
    end
  end
end
