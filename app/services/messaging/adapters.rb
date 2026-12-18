module Messaging
  # Adapter registry. Every adapter responds to:
  #   deliver(channel:, destination:, message:) → Messaging::DeliveryResult
  #   provider_name                             → String (recorded per delivery)
  #   live_capable?                             → reaches a real person?
  # Adapters return sanitized error codes and never raise or log with the body
  # or the full destination. There is deliberately NO logging adapter: a
  # message (which may carry a one-time code) must never be printed or logged.
  module Adapters
    REGISTRY = {
      "fake"          => "Messaging::Adapters::Fake",
      "email"         => "Messaging::Adapters::Email",
      "meta_whatsapp" => "Messaging::Adapters::MetaWhatsapp"
    }.freeze

    class Unknown < ArgumentError; end

    module_function

    def fetch(name)
      class_name = REGISTRY[name.to_s] or raise Unknown, "unknown messaging adapter #{name.to_s.inspect}"
      class_name.constantize
    end
  end
end
