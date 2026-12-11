module OrganizationAccess
  # Clears refresh-token grace payloads (T-2) once their 10-second window has
  # passed (audit M2). The payload holds the encrypted pair a refresh issued —
  # including the session's live refresh token — so it must not outlive the
  # window. Runs every minute (config/recurring.yml); idempotent. The Refresher
  # also clears payloads on the next rotation and on any reuse.
  class ApiTokenReplaySweepJob < ApplicationJob
    queue_as :background

    def perform(now: Time.current)
      ApiRefreshToken.where.not(replay_payload: nil).where(used_at: ...(now - ApiTokens::REFRESH_GRACE))
                     .update_all(replay_payload: nil)
    end
  end
end
