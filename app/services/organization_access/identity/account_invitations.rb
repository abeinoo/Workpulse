module OrganizationAccess
  module Identity
    # The administrator's side of account invitations (owner-approved
    # 2026-12-27; docs/architecture/account_invitations.md): issue a link for an
    # existing, pending employee account, or revoke the open one.
    #
    # Authorization stays with the caller (UserPolicy#invite? /
    # #revoke_invitation?). This service adds the invariants every caller relies
    # on: the same business, an active and still pending account, one open
    # invitation per account (a new one supersedes the old one), a link that is
    # bound to the contacts stored right now, and a fail-closed audit entry.
    #
    # The plain token exists only in the returned Issued value: the caller
    # shows it once and never stores, logs or redirects with it. Issued also
    # says how many unfinished invitations the new one replaced (revoked as
    # superseded), so the caller can tell the administrator the old link no
    # longer works — an issued link can never be shown again.
    class AccountInvitations
      include AuditLoggable

      Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }
      Issued = Data.define(:invitation, :token, :replaced_count)

      TOKEN_BYTES = 32

      # The audit entries of the automatic revocations (User save hooks:
      # deactivation, contact change). Fail-open: the revoked rows themselves
      # record reason, time and administrator; a deactivation is never blocked
      # by its audit entry.
      def self.audit_revocation!(user:, invitation_ids:, reason:, actor:)
        new.send(:audit_automatic_revocation, user: user, invitation_ids: invitation_ids, reason: reason, actor: actor)
      end

      # The account's open (unfinished, unexpired) invitation, or nil.
      def self.open_for(user, now: Time.current)
        AccountInvitation.unfinished.where(user_id: user.id).where("expires_at > ?", now).order(:id).last
      end

      def issue!(actor:, user_id:, now: Time.current)
        token = SecureRandom.urlsafe_base64(TOKEN_BYTES)
        invitation = nil
        replaced_count = 0
        User.transaction do
          user = User.where(business_id: actor.business_id).lock.find(user_id)
          return failure(:not_eligible) unless issuable?(actor, user)

          superseded = AccountInvitation.unfinished.where(user_id: user.id).lock.to_a
          superseded.each do |previous|
            previous.update!(revoked_at: now, revoke_reason: "superseded", revoked_by: actor,
                             grant_digest: nil, grant_expires_at: nil)
          end
          invitation = AccountInvitation.create!(
            business_id: user.business_id, user: user, created_by: actor,
            token_digest: AccountInvitation.digest(:token, token),
            email_digest: AccountInvitation.contact_digest(user, "email"),
            phone_digest: AccountInvitation.contact_digest(user, "phone_number"),
            expires_at: now + AccountInvitation::LIFETIME
          )
          log_audit!(actor: actor, auditable: invitation, action: "account_invitation_created",
                     metadata: { user_id: user.id, expires_at: invitation.expires_at.iso8601,
                                 contacts: User::CONTACT_KINDS.select { |kind| user.public_send(kind).present? },
                                 superseded_invitation_ids: superseded.map(&:id) }.compact_blank)
          replaced_count = superseded.size
        end
        Result.new(ok: true, record: Issued.new(invitation: invitation, token: token, replaced_count: replaced_count))
      rescue ActiveRecord::RecordNotFound
        failure(:not_eligible)
      rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid, AuditLoggable::AuditWriteFailed
        failure(:issue_failed)
      end

      def revoke!(actor:, user_id:, now: Time.current)
        revoked = []
        User.transaction do
          user = User.where(business_id: actor.business_id).lock.find(user_id)
          revoked = AccountInvitation.unfinished.where(user_id: user.id).lock.to_a
          return failure(:no_open_invitation) if revoked.empty?

          revoked.each do |invitation|
            invitation.update!(revoked_at: now, revoke_reason: "revoked", revoked_by: actor,
                               grant_digest: nil, grant_expires_at: nil)
            log_audit!(actor: actor, auditable: invitation, action: "account_invitation_revoked",
                       metadata: { user_id: user.id, reason: "revoked" })
          end
        end
        Result.new(ok: true, record: revoked)
      rescue ActiveRecord::RecordNotFound
        failure(:no_open_invitation)
      rescue ActiveRecord::RecordInvalid, AuditLoggable::AuditWriteFailed
        failure(:revoke_failed)
      end

      private

      def issuable?(actor, user)
        user.business_id == actor.business_id && user.id != actor.id && user.active? && user.pending_activation? &&
          user.business&.active?
      end

      def audit_automatic_revocation(user:, invitation_ids:, reason:, actor:)
        AccountInvitation.where(id: invitation_ids).find_each do |invitation|
          log_audit(actor: actor, auditable: invitation, action: "account_invitation_revoked",
                    metadata: { user_id: user.id, reason: reason.to_s })
        end
      end

      def failure(error) = Result.new(ok: false, error: error)
    end
  end
end
