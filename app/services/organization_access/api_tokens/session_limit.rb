module OrganizationAccess
  module ApiTokens
    # T-3: at most MAX_LIVE_SESSIONS per user, whatever the transport. Makes room
    # for one more by revoking the least recently used. The caller holds the user
    # row lock.
    module SessionLimit
      module_function

      def make_room!(user, now)
        live = ApiSession.live(now).where(user_id: user.id).order(Arel.sql("COALESCE(last_used_at, created_at) ASC"))
        excess = live.count - (MAX_LIVE_SESSIONS - 1)
        return unless excess.positive?

        ApiSession.where(id: live.limit(excess).pluck(:id))
                  .update_all(revoked_at: now, revoked_reason: "session_limit", revoked_by_id: user.id, updated_at: now)
      end
    end
  end
end
