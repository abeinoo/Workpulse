# Contact trust badges (OTP TQ-1): legacy / unverified / verified for a user's
# phone number or email. Reads loaded columns only (no query).
module ContactTrustHelper
  CONTACT_TRUST_BADGE_CLASSES = {
    "verified"   => "badge badge-success",
    "legacy"     => "badge badge-neutral",
    "unverified" => "badge badge-warning"
  }.freeze

  def contact_trust_badge(user, kind)
    status = user.contact_status(kind)
    return "".html_safe if status.nil?

    content_tag(:span, t("contact_trust.#{status}"), class: "#{CONTACT_TRUST_BADGE_CLASSES.fetch(status)} badge-xs",
                                                     title: t("contact_trust.hints.#{status}"))
  end
end
