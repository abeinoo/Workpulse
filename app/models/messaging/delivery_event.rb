module Messaging
  # One provider status callback for a delivery (append-only). (provider,
  # provider_event_id) is unique, so a callback the provider repeats is
  # recorded once. Holds no body, no destination and no provider payload.
  class DeliveryEvent < ApplicationRecord
    self.table_name = "messaging_delivery_events"

    STATUSES = %w[accepted delivered read failed].freeze

    belongs_to :delivery, class_name: "Messaging::Delivery", inverse_of: :events

    validates :provider, :provider_event_id, :occurred_at, presence: true
    validates :status, inclusion: { in: STATUSES }
    validates :failure_kind, inclusion: { in: Messaging::FAILURE_KINDS }, allow_nil: true

    def readonly? = persisted?
  end
end
