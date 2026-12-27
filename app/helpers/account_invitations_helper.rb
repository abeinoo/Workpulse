# The administrator's sharing aids for a freshly issued account invitation
# (docs/architecture/account_invitations.md): the message to send, in the
# employee's language, and a WhatsApp link that opens it addressed to the
# employee's stored number. Nothing is sent by Work Pulse; the administrator
# sends it by hand.
module AccountInvitationsHelper
  Share = Data.define(:message, :whatsapp_url, :locale) do
    def self.for(user:, link:)
      locale = [ user.preferred_locale, user.business&.default_locale, I18n.default_locale ].map(&:to_s)
                                                                                             .find { |value| %w[en ar].include?(value) }
      message = I18n.t("account_invitations.admin.message", locale: locale, name: user.first_name.to_s.strip,
                                                            business: user.business.name, link: link)
      new(message: message, whatsapp_url: whatsapp_url(user, message), locale: locale)
    end

    # https://wa.me/<international number without "+">?text=… — nil when the
    # stored number cannot be read as an international number.
    def self.whatsapp_url(user, message)
      number = OrganizationAccess::Identity::Destination.phone(user.phone_number, country: user.business&.phone_country)
      return nil if number.blank?

      "https://wa.me/#{number.delete_prefix('+')}?text=#{ERB::Util.url_encode(message)}"
    end
  end
end
