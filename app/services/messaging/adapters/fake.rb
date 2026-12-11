module Messaging
  module Adapters
    # Development and test adapter. Keeps rendered messages in a bounded,
    # process-local, in-memory inbox that tests read. Nothing is printed,
    # logged, persisted or sent. Live-capable only in the test environment, so
    # no flow can be switched on in development or production with it.
    module Fake
      Delivered = Data.define(:channel, :destination, :subject, :body, :template, :variables, :at)
      MAX_INBOX = 200

      @inbox    = []
      @failures = []
      @mutex    = Mutex.new

      class << self
        def provider_name = "fake"
        def live_capable? = Rails.env.test?

        def deliver(channel:, destination:, message:)
          @mutex.synchronize do
            if (failure = @failures.shift)
              return DeliveryResult.new(status: :failed, retryable: failure[:retryable], error_code: failure[:error_code])
            end

            @inbox << Delivered.new(channel: channel, destination: destination, subject: message.subject,
                                    body: message.body, template: message.template,
                                    variables: message.variables, at: Time.current)
            @inbox.shift while @inbox.size > MAX_INBOX
          end
          DeliveryResult.new(status: :sent, retryable: false, error_code: nil)
        end

        def inbox = @mutex.synchronize { @inbox.dup }

        def last_to(destination) = inbox.reverse.find { |m| m.destination == destination }

        # Test hook: the next `count` deliveries fail with this result.
        def fail_next!(count = 1, retryable: true, error_code: "timeout")
          @mutex.synchronize { count.times { @failures << { retryable: retryable, error_code: error_code } } }
        end

        def clear!
          @mutex.synchronize do
            @inbox.clear
            @failures.clear
          end
        end
      end
    end
  end
end
