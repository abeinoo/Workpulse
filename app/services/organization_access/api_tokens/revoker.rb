module OrganizationAccess
  module ApiTokens
    # Session revocation (design §6.6, §12): atomic, idempotent, set-based
    # UPDATEs (no lock held across a loop), audited with the acting user.
    class Revoker
      include AuditLoggable

      def self.revoke!(...) = new.revoke!(...)
      def self.revoke_all!(...) = new.revoke_all!(...)

      def revoke!(session:, reason:, actor:)
        now = Time.current
        count = ApiSession.where(id: session.id, revoked_at: nil)
                          .update_all(revoked_at: now, revoked_reason: reason.to_s, revoked_by_id: actor&.id, updated_at: now)
        if count.positive? && actor
          log_audit(actor: actor, auditable: session, action: "api_session_revoked",
                    metadata: { session: session.public_id, reason: reason.to_s })
        end
        count
      end

      def revoke_all!(user_id:, reason:, actor:)
        now = Time.current
        count = ApiSession.where(user_id: user_id, revoked_at: nil)
                          .update_all(revoked_at: now, revoked_reason: reason.to_s, revoked_by_id: actor&.id, updated_at: now)
        if count.positive? && actor
          log_audit(actor: actor, auditable: User.find(user_id), action: "api_sessions_revoked_all",
                    metadata: { reason: reason.to_s, count: count })
        end
        count
      end
    end
  end
end
