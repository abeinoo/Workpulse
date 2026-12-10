module OrganizationAccess
  # API token retention (PR #223 §7.7; decision T-6), daily:
  #   * access tokens 1 day after expiry, refresh tokens 30 days after their
  #     session ended — pure credential rows;
  #   * grace replay payloads (T-2) older than a minute are cleared;
  #   * last_used_ip erased once a session ended more than 90 days ago;
  #   * session rows deleted 1 year after they ended.
  class ApiTokenRetentionJob < ApplicationJob
    queue_as :background

    ENDED_AT = Arel.sql("COALESCE(revoked_at, LEAST(absolute_expires_at, idle_expires_at))")

    def perform(now: Time.current)
      ApiAccessToken.where(expires_at: ...(now - 1.day)).in_batches(of: 5_000).delete_all
      ApiRefreshToken.where.not(replay_payload: nil).where(used_at: ...(now - 1.minute)).update_all(replay_payload: nil)

      ended = ->(before) { ApiSession.where("#{ENDED_AT} < ?", before) }
      ApiRefreshToken.where(api_session_id: ended.call(now - 30.days).select(:id)).in_batches(of: 5_000).delete_all
      ended.call(now - ApiTokens::IP_RETENTION).where.not(last_used_ip: nil).update_all(last_used_ip: nil)
      ended.call(now - ApiTokens::SESSION_RETENTION).in_batches(of: 1_000).delete_all
    end
  end
end
