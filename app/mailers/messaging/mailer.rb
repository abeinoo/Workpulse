module Messaging
  # Mail for Messaging::Adapters::Email. The text was rendered by
  # Messaging::Templates and is always the text/plain part. Templates listed in
  # HTML_TEMPLATES also get a designed text/html part
  # (app/views/messaging/mailer/<template>.html.erb) in the message's locale:
  # self-contained, table-based, inline styles, no images, links or tracking.
  # Everything else stays a single text/plain message.
  class Mailer < ApplicationMailer
    HTML_TEMPLATES = %w[verification_code].freeze

    def plain_message(to:, subject:, body:, from: nil, template: nil, variables: {}, locale: nil)
      headers = { to: to, subject: subject }
      headers[:from] = from if from.present?
      return mail(headers.merge(content_type: "text/plain", body: body)) unless HTML_TEMPLATES.include?(template.to_s)

      I18n.with_locale(email_locale(locale)) do
        @subject   = subject
        @variables = variables.to_h.symbolize_keys
        @rtl       = I18n.locale.to_s == "ar"
        mail(headers) do |format|
          format.text { render plain: body }
          format.html { render "messaging/mailer/#{template}", layout: false }
        end
      end
    end

    private

    def email_locale(locale)
      I18n.available_locales.map(&:to_s).include?(locale.to_s) ? locale.to_s : I18n.default_locale.to_s
    end
  end
end
