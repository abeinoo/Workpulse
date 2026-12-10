module Verification
  # Expires open challenges past their hard lifetime and drops their encrypted
  # destinations (recurring every 10 minutes). Verify / resend also expire
  # lazily; this keeps destinations from lingering at rest.
  class ExpiryJob < ApplicationJob
    queue_as :background

    def perform
      Challenge.open_states.where(created_at: ...Policy::CHALLENGE_LIFETIME.ago)
               .in_batches(of: 1_000)
               .update_all(status: "expired", destination: nil, updated_at: Time.current)
    end
  end
end
