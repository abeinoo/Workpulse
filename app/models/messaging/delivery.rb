module Messaging
  # One delivery attempt (append-only). Holds no message body and no plain
  # destination — only Messaging.destination_digest. business_id is a plain
  # column (Infrastructure must not reference domain models).
  #
  # The final outcome of an accepted message arrives later as provider status
  # callbacks (Messaging::DeliveryEvent rows); the attempt row itself is never
  # changed. A fallback attempt points at the failed attempt it replaces
  # (fallback_of_id, at most one per failed attempt).
  class Delivery < ApplicationRecord
    self.table_name = "messaging_deliveries"

    STATUSES = %w[sent failed skipped].freeze

    belongs_to :fallback_of, class_name: "Messaging::Delivery", optional: true
    has_many :events, class_name: "Messaging::DeliveryEvent", inverse_of: :delivery

    validates :channel, inclusion: { in: Messaging::CHANNELS }
    validates :status, inclusion: { in: STATUSES }
    validates :failure_kind, inclusion: { in: Messaging::FAILURE_KINDS }, allow_nil: true
    validates :category, :template, :destination_digest, :provider, presence: true

    scope :attempted, -> { where(status: %w[sent failed]) }

    def readonly? = persisted?

    def self.record!(channel:, category:, template:, destination:, provider:, result:, business_id: nil,
                     idempotency_key: nil, fallback_of_id: nil, fallback_reason: nil)
      create!(channel: channel, category: category.to_s, template: template.to_s,
              destination_digest: Messaging.destination_digest(destination), provider: provider,
              status: result.status.to_s, error_code: result.error_code, business_id: business_id,
              failure_kind: result.failed? ? result.failure_kind&.to_s : nil,
              provider_message_id: result.provider_message_id, idempotency_key: idempotency_key,
              fallback_of_id: fallback_of_id, fallback_reason: fallback_reason)
    end

    # Attempts (sent or failed) to one destination in a category since `time`.
    def self.attempts_to(destination_digest:, category:, since:)
      attempted.where(destination_digest: destination_digest, category: category.to_s)
               .where(created_at: since..).count
    end

    # The recorded outcome, as Messaging.deliver returned it.
    def to_result
      DeliveryResult.new(status: status.to_sym, retryable: failure_kind == "transient", error_code: error_code,
                         failure_kind: failure_kind&.to_sym, provider_message_id: provider_message_id, delivery_id: id)
    end
  end
end
