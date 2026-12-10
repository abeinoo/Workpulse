module Messaging
  # One delivery attempt (append-only). Holds no message body and no plain
  # destination — only Messaging.destination_digest. business_id is a plain
  # column (Infrastructure must not reference domain models).
  class Delivery < ApplicationRecord
    self.table_name = "messaging_deliveries"

    STATUSES = %w[sent failed skipped].freeze

    validates :channel, inclusion: { in: Messaging::CHANNELS }
    validates :status, inclusion: { in: STATUSES }
    validates :category, :template, :destination_digest, :provider, presence: true

    scope :attempted, -> { where(status: %w[sent failed]) }

    def readonly? = persisted?

    def self.record!(channel:, category:, template:, destination:, provider:, result:, business_id: nil)
      create!(channel: channel, category: category.to_s, template: template.to_s,
              destination_digest: Messaging.destination_digest(destination), provider: provider,
              status: result.status.to_s, error_code: result.error_code, business_id: business_id)
    end

    # Attempts (sent or failed) to one destination in a category since `time`.
    def self.attempts_to(destination_digest:, category:, since:)
      attempted.where(destination_digest: destination_digest, category: category.to_s)
               .where(created_at: since..).count
    end
  end
end
