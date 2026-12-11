module Messaging
  # Deletes delivery log rows older than the retention period (12 months, OTP
  # D15). The rows hold no body and no plain destination; deletion keeps the
  # log bounded. Recurring daily (config/recurring.yml).
  class RetentionJob < ApplicationJob
    queue_as :background

    RETENTION = 12.months

    def perform
      Messaging::Delivery.where(created_at: ...RETENTION.ago).in_batches(of: 5_000).delete_all
    end
  end
end
