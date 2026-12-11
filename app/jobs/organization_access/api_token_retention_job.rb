module OrganizationAccess
  # API token retention (PR #223 §7.7; decision T-6), daily:
  #   * access tokens 1 day after expiry, refresh tokens 30 days after their
  #     session ended — pure credential rows;
  #   * grace replay payloads (T-2) older than a minute are cleared;
  #   * last_used_ip erased 90 days after it was collected (T-6);
  #   * session rows deleted 1 year after they ended.
  class ApiTokenRetentionJob < ApplicationJob
    queue_as :background

    ENDED_AT = Arel.sql("COALESCE(revoked_at, LEAST(absolute_expires_at, idle_expires_at))")

    def perform(now: Time.current)
      ApiAccessToken.where(expires_at: ...(now - 1.day)).in_batches(of: 5_000).delete_all
      ApiRefreshToken.where.not(replay_payload: nil).where(used_at: ...(now - 1.minute)).update_all(replay_payload: nil)

      ended = ->(before) { ApiSession.where("#{ENDED_AT} < ?", before) }
      ApiRefreshToken.where(api_session_id: ended.call(now - 30.days).select(:id)).in_batches(of: 5_000).delete_all
      # T-6: an IP is kept 90 days from its COLLECTION, live session or not.
      # last_used_ip is only ever written together with last_used_at (issue,
      # refresh, authenticated use), so last_used_at is its collection time.
      ApiSession.where.not(last_used_ip: nil).where(last_used_at: ...(now - ApiTokens::IP_RETENTION))
                .update_all(last_used_ip: nil)
      ended.call(now - ApiTokens::SESSION_RETENTION).in_batches(of: 1_000).delete_all
    end
  end
end
