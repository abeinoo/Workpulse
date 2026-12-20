# The one sender identity of 3asb's own email (one-time codes, notices and the
# operator smoke test): display name "3asb", address no-reply@3asb.com
# (docs/operations/resend_email_configuration.md). Every sender value in the
# code and configuration comes from here; nothing else spells it out.
#
# RESEND_FROM_EMAIL may override it for a deployment; blank means the default.
module MailDelivery
  DEFAULT_SENDER = "3asb <no-reply@3asb.com>".freeze

  def self.sender(env = ENV)
    value = env["RESEND_FROM_EMAIL"].to_s.strip
    value.empty? ? DEFAULT_SENDER : value
  end
end
