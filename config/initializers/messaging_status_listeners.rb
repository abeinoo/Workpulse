# Provider delivery-status listeners (Messaging::StatusCallbacks). Messaging is
# provider- and purpose-neutral; Verification subscribes to learn the outcome
# of one-time-code deliveries (WhatsApp → SMS fallback, delivery_state).
# Registered by name, so a code reload replaces rather than duplicates it.
Rails.application.config.to_prepare do
  Messaging::StatusCallbacks.subscribe("verification", ->(update) { Verification::DeliveryStatus.apply(update) })
end
