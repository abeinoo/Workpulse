# The one sender identity of 3asb's own email (one-time codes, notices and the
# operator smoke test): display name "3asb", address no-reply@3asb.com
# (docs/operations/resend_email_configuration.md). Every sender value in the
# code and configuration comes from here; nothing else spells it out.
#
# RESEND_FROM_EMAIL may override it for a deployment; blank means the default.
# Production accepts only an address at SENDER_DOMAIN, the domain verified in
# Resend (Deployment::EmailReadinessGuard refuses to boot otherwise).
module MailDelivery
  DEFAULT_SENDER = "3asb <no-reply@3asb.com>".freeze
  SENDER_DOMAIN  = "3asb.com".freeze

  def self.sender(env = ENV)
    value = env["RESEND_FROM_EMAIL"].to_s.strip
    value.empty? ? DEFAULT_SENDER : value
  end

  # The domain of a sender ("Name <user@domain>" or "user@domain"), downcased;
  # nil when it is not a single address.
  def self.sender_domain(value = sender)
    text = value.to_s.strip
    return nil if text.count("<") > 1 || text.count(">") > 1 || text.count("@") != 1 || text.include?(",")

    address = text[/<([^<>]+)>\z/, 1] || text
    local, at, domain = address.strip.rpartition("@")
    return nil if at.empty? || local.empty? || domain.empty? || "#{local}#{domain}".match?(/[\s<>,]/)

    domain.downcase
  end

  # Exactly SENDER_DOMAIN (no subdomain, no look-alike).
  def self.sender_domain_allowed?(value = sender) = sender_domain(value) == SENDER_DOMAIN
end
