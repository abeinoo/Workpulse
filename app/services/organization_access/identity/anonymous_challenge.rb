module OrganizationAccess
  module Identity
    # Issues the challenge of an anonymous start (activation, recovery): a real
    # challenge to the account's stored contact when the account is eligible,
    # otherwise a decoy that behaves identically (§9, enumeration parity). An
    # eligible account whose contact cannot be delivered to right now (no
    # phone_country, country not allowed) also gets a decoy, so deliverability
    # never reveals that the account exists. Only account-independent problems
    # (malformed identifier, channel of the wrong kind, channel unavailable)
    # are returned as errors.
    module AnonymousChallenge
      Result = Struct.new(:ok, :record, :error, :retry_after, keyword_init: true) { def ok? = ok }

      module_function

      def issue(identifier:, channel:, purpose:, locale:, account: nil)
        typed = identifier.to_s.strip
        kind  = Destination.kind_of(typed)
        requested = channel.to_s.presence
        return failure(:invalid_destination) unless plausible?(typed, kind)
        return failure(:invalid_channel) unless requested.nil? || Destination.channels_for_kind(kind).include?(requested)

        # Account-independent: blank or WhatsApp → WhatsApp when available, else
        # SMS (channel policy 2026-12-16); real and decoy get the same channel.
        channel = Verification.preferred_channel(kind, requested)
        return failure(:channel_unavailable) unless Messaging.available?(channel)

        # The same account-independent supersede key for real and decoy
        # challenges (audit H1): a repeated start for the same typed identifier,
        # in any format, supersedes the previous challenge identically.
        key = lookup_key(typed)
        if account
          destination = Destination.canonical(account.public_send(AccountLookup.matched_kind(typed)), business: account.business)
          if destination
            real = Verification.issue(purpose: purpose, channel: channel, destination: destination, locale: locale,
                                      subject: account, business_id: account.business_id, supersede_key: key)
            return wrap(real) unless real.error == :invalid_destination
          end
        end

        wrap Verification.issue(purpose: purpose, channel: channel, destination: decoy_destination(typed, kind),
                                locale: locale, decoy: true, supersede_key: key)
      end

      # What was typed, reduced to the identity a person means: a phone in any
      # equivalent format (PhoneNumber.comparison_key) or a lower-cased email.
      def lookup_key(identifier)
        typed = identifier.to_s.strip
        return "email:#{typed.downcase}" if typed.include?("@")

        "phone:#{PhoneNumber.comparison_key(typed) || typed.gsub(/\D/, '')}"
      end

      # Shape checks that depend only on what was typed.
      def plausible?(typed, kind)
        return typed.match?(URI::MailTo::EMAIL_REGEXP) if kind == :email

        digits = typed.tr("٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹", "01234567890123456789").gsub(/[^\d]/, "")
        digits.length.between?(7, 15)
      end

      # A decoy needs a well-formed destination for its masked hint; it is never
      # stored or delivered.
      def decoy_destination(typed, kind)
        return typed.downcase if kind == :email

        "+#{typed.tr('٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789').gsub(/[^\d]/, '').delete_prefix('00')}"
      end

      def wrap(result) = Result.new(ok: result.ok?, record: result.record, error: result.error, retry_after: result.retry_after)
      def failure(error) = Result.new(ok: false, error: error)
    end
  end
end
