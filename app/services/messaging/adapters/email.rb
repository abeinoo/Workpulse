module Messaging
  module Adapters
    # Email through ActionMailer, delivered synchronously (deliver_now) so the
    # message never lands in a job argument. ActionMailer logs the whole mail at
    # DEBUG level, so delivery runs with the logger raised to INFO.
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
                                      from: Messaging::Config.channel("email").sender).deliver_now
          end
          DeliveryResult.new(status: :sent, retryable: false, error_code: nil)
        rescue Net::SMTPFatalError, Net::SMTPSyntaxError, ArgumentError => e
          # A permanent SMTP error may be provider-wide (e.g. authentication), so
          # it keeps counting towards the circuit breaker (failure_kind :provider).
          DeliveryResult.new(status: :failed, retryable: false, error_code: "rejected:#{e.class.name}")
        rescue StandardError => e
          DeliveryResult.new(status: :failed, retryable: true, error_code: "unreachable:#{e.class.name}")
        end

        private

        def quietly(&block)
          logger = ActionMailer::Base.logger
          return yield unless logger.respond_to?(:silence)

          logger.silence(::Logger::INFO, &block)
        end
      end
    end
  end
end
