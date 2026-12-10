module Verification
  # OTP D15: deletes challenges older than 12 months (recurring daily).
  class RetentionJob < ApplicationJob
    queue_as :background

    RETENTION = 12.months

    def perform
      Challenge.where(created_at: ...RETENTION.ago).in_batches(of: 5_000).delete_all
    end
  end
end
