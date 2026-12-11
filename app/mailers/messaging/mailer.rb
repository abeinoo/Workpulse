module Messaging
  # Plain-text mail for Messaging::Adapters::Email. No template file: the body
  # was rendered by Messaging::Templates.
  class Mailer < ApplicationMailer
    def plain_message(to:, subject:, body:, from: nil)
      headers = { to: to, subject: subject, content_type: "text/plain", body: body }
      headers[:from] = from if from.present?
      mail(headers)
    end
  end
end
