require Rails.root.join("lib/mail_delivery/resend_smtp").to_s

module Messaging
  # Operator-only email delivery check (docs/operations/resend_email_configuration.md §5),
  # run by `bin/rails "messaging:smoke_test_email[recipient]" CONFIRM=yes` from a shell
  # on the server — there is no web, API or job entry point.
  #
  # Sends ONE fixed message (no code, no account data, no caller-supplied text)
  # through the email adapter directly, so it works while the channel is still
  # enabled: false / live: false, writes no database row and does not touch the
  # circuit breaker. Returns only a status, a random reference (printed in the
  # subject so the operator can find the message) and a sanitized error code.
  # Nothing about the recipient, the content or the credentials is logged: the
  # email adapter holds Action Mailer's logger at WARN for every send.
  module SmokeTest
    SUBJECT = "3asb email delivery test (ref %<reference>s)".freeze
    BODY = <<~TEXT.freeze
      This is an email delivery test sent by a 3asb operator.

      It contains no code and needs no action. Reference: %<reference>s
    TEXT
    MAX_RECIPIENT_LENGTH = 254

    Outcome = Data.define(:status, :reference, :error_code) do
      def accepted? = status == :accepted
    end

    module_function

    def email(recipient:)
      address = recipient.to_s.strip
      unless address.length <= MAX_RECIPIENT_LENGTH && address.match?(URI::MailTo::EMAIL_REGEXP) && address.count("@") == 1
        return refused(:invalid_recipient)
      end
      return refused(:no_sender) if Config.channel("email").sender.to_s.strip.empty?
      return refused(:smtp_not_configured) if ActionMailer::Base.delivery_method == :smtp && MailDelivery::ResendSmtp.from_env.nil?

      reference = SecureRandom.alphanumeric(8).upcase
      message = Templates::Message.new(subject: format(SUBJECT, reference: reference), body: format(BODY, reference: reference),
                                       template: "smoke_test", variables: {})
      result = Adapters::Email.deliver(channel: "email", destination: address, message: message)
      Outcome.new(status: result.sent? ? :accepted : :failed, reference: reference, error_code: result.error_code)
    end

    # Operator-only WhatsApp delivery check (docs/operations/whatsapp_otp_activation.md),
    # run by `bin/rails "messaging:smoke_test_whatsapp[+E164,locale]" CONFIRM=yes`
    # on the server, to the operator's OWN phone, with the owner's approval.
    #
    # Sends ONE approved authentication template (the only kind Meta allows
    # here) through the Meta adapter directly, so it works while the whatsapp
    # channel is still enabled: false / live: false. The code in it is random,
    # generated here, never stored, never printed and valid for nothing — no
    # challenge exists. No database row is written and the circuit breaker is
    # not touched; the delivery callback for it is answered as `unknown`.
    # Returns the status, Meta's message id (wamid — not secret; it lets the
    # operator match the webhook log) and a sanitized error code.
    def whatsapp(destination:, locale: I18n.default_locale)
      adapter = Adapters::MetaWhatsapp
      number = destination.to_s.strip
      parsed = Phonelib.parse(number)
      return refused(:invalid_destination) unless number.match?(/\A\+[1-9]\d{6,14}\z/) && parsed.valid? && parsed.e164 == number
      return refused(:invalid_locale) unless I18n.available_locales.map(&:to_s).include?(locale.to_s)
      return refused(:not_production) unless adapter.network_allowed?
      return refused(:not_configured) unless adapter.live_capable?

      message = Templates::Message.new(subject: nil, body: "", template: "verification_code",
                                       variables: { code: format("%06d", SecureRandom.random_number(1_000_000)) }, locale: locale.to_s)
      result = adapter.deliver(channel: "whatsapp", destination: number, message: message)
      Outcome.new(status: result.sent? ? :accepted : :failed, reference: result.provider_message_id,
                  error_code: result.error_code)
    end

    def refused(reason) = Outcome.new(status: :refused, reference: nil, error_code: reason.to_s)
  end
end
