module OrganizationAccess
  module Identity
    # The mailbox an email address delivers to, for RATE LIMITING only
    # (docs/architecture/authentication_modernization.md §8): lower-cased,
    # without a "+tag", and for Gmail without dots and with googlemail.com
    # folded into gmail.com. Variations of one inbox therefore share one bucket.
    # Never used to find or match an account — accounts are matched on the
    # exact (case-insensitive) address only.
    module MailboxKey
      GMAIL_DOMAINS = %w[gmail.com googlemail.com].freeze

      module_function

      def for(email)
        value = email.to_s.strip.downcase
        local, domain = value.split("@", 2)
        return value if local.blank? || domain.blank?

        local = local.split("+", 2).first.to_s
        if GMAIL_DOMAINS.include?(domain)
          local = local.delete(".")
          domain = "gmail.com"
        end
        "#{local}@#{domain}"
      end

      def digest(email) = Digest::SHA256.hexdigest("mailbox:#{self.for(email)}")
    end
  end
end
