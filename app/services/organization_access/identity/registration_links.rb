module OrganizationAccess
  module Identity
    # Create / rotate / revoke a business's registration link (D3), under the
    # business row lock, audited. Rotation revokes the active link and creates
    # a new one in one transaction; the old token stops working at once.
    class RegistrationLinks
      include AuditLoggable

      Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

      def rotate!(actor:)
        # The token is stored Active-Record-encrypted: never attempt the write
        # without encryption keys (M5; migration safety review 2026-12-11).
        return Result.new(ok: false, error: :encryption_unavailable) unless EncryptionReadiness.ready?

        link = nil
        Business.transaction do
          business = Business.lock.find(actor.business_id)
          previous = BusinessRegistrationLink.active.where(business_id: business.id, branch_id: nil).lock.first
          previous&.update!(revoked_at: Time.current, revoked_by: actor)
          token = SecureRandom.urlsafe_base64(32)
          link = BusinessRegistrationLink.create!(business: business, token: token,
                                                  token_digest: BusinessRegistrationLink.digest(token), created_by: actor)
          log_audit!(actor: actor, auditable: link, action: previous ? "registration_link_rotated" : "registration_link_created",
                     metadata: { previous_link_id: previous&.id }.compact)
        end
        Result.new(ok: true, record: link)
      end

      def revoke!(actor:)
        revoked = nil
        Business.transaction do
          Business.lock.find(actor.business_id)
          revoked = BusinessRegistrationLink.active.where(business_id: actor.business_id, branch_id: nil).lock.first
          next unless revoked

          revoked.update!(revoked_at: Time.current, revoked_by: actor)
          log_audit!(actor: actor, auditable: revoked, action: "registration_link_revoked")
        end
        revoked ? Result.new(ok: true, record: revoked) : Result.new(ok: false, error: :no_active_link)
      end

      def self.active_for(business) = BusinessRegistrationLink.active.find_by(business_id: business.id, branch_id: nil)
    end
  end
end
