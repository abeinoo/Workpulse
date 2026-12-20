module Messaging
  module Adapters
    # Email through ActionMailer, delivered synchronously (deliver_now) so the
    # message never lands in a job argument. ActionMailer logs the whole mail at
    # DEBUG and a "Delivered / Failed delivery … error_message=…" line at INFO;
    # the failure line quotes the SMTP server's reply, which can name the
    # recipient. (Rails 8.1 emits that event only when the logger is at DEBUG.)
    # Delivery runs with the mailer logger raised to WARN, so neither the
    # recipient, the content (codes) nor the SMTP reply reaches the log whatever
    # that gating does. The outcome is recorded as a sanitized error code only.
    # Production needs SMTP (or an API delivery method) configured and the
    # channel marked live in config/messaging.yml after a smoke test.
    module Email
      class << self
        def provider_name = "action_mailer"
        def live_capable? = true
        def status_callbacks? = false

        # idempotency_key: accepted for the adapter interface; SMTP has none.
        def deliver(channel:, destination:, message:, idempotency_key: nil)
          quietly do
            Messaging::Mailer.plain_message(to: destination, subject: message.subject, body: message.body,
                                            from: Messaging::Config.channel("email").sender,
                                            template: message.template, variables: message.variables,
                                            locale: message.locale).deliver_now
          end
          DeliveryResult.new(status: :sent, retryable: false, error_code: nil)
        rescue Net::SMTPAuthenticationError, Net::SMTPFatalError, Net::SMTPSyntaxError, ArgumentError => e
          # A permanent SMTP error may be provider-wide (a rejected or revoked
          # API key is Net::SMTPAuthenticationError, which is not an
          # SMTPFatalError), so it keeps counting towards the circuit breaker
          # (failure_kind :provider) and is never retried with a fresh code.
          DeliveryResult.new(status: :failed, retryable: false, error_code: "rejected:#{e.class.name}")
        rescue StandardError => e
          DeliveryResult.new(status: :failed, retryable: true, error_code: "unreachable:#{e.class.name}")
        end

        private

        def quietly(&block)
          logger = ActionMailer::Base.logger
          return yield unless logger.respond_to?(:silence)

          logger.silence(::Logger::WARN, &block)
        end
      end
    end
  end
end
