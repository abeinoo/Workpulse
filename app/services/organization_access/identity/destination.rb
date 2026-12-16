module OrganizationAccess
  module Identity
    # Canonical delivery destinations (OTP §11, D13). Phones: E.164 through
    # phonelib, reading national-format numbers with the business's
    # phone_country (no default — without it only +… numbers are canonical).
    # Emails: stripped and lower-cased. Returns nil when the value cannot be
    # delivered to. Stored numbers are never rewritten.
    module Destination
      module_function

      def kind_of(value)
        value.to_s.include?("@") ? :email : :phone
      end

      def canonical(value, business:)
        kind_of(value) == :email ? email(value) : phone(value, country: business&.phone_country)
      end

      def phone(value, country:)
        digits = value.to_s.tr("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹", "01234567890123456789").strip
        digits = "+#{digits.delete_prefix('00')}" if digits.start_with?("00")
        return nil if digits.blank?
        return nil if !digits.start_with?("+") && country.blank?

        parsed = Phonelib.parse(digits, country.presence)
        parsed.valid? ? parsed.e164 : nil
      end

      def email(value)
        normalized = value.to_s.strip.downcase
        normalized.match?(URI::MailTo::EMAIL_REGEXP) ? normalized : nil
      end

      def digest(canonical_value) = Verification.digest_destination(canonical_value)

      # Channels valid for a kind (user_choice among these).
      # Phone: WhatsApp first (the default channel, policy 2026-12-16), then SMS.
      def channels_for_kind(kind) = kind.to_sym == :email ? %w[email] : %w[whatsapp sms]
    end
  end
end
