module OrganizationAccess
  module Identity
    module Google
      # The one writer of a new live Google link (docs/architecture/google_sign_in.md §8;
      # docs/architecture/authentication_modernization.md §6), shared by the
      # explicit link (Link: session + password + link nonce) and the automatic
      # link of a first Google sign-in (AutoLink: verified, authoritative,
      # exactly matching email).
      #
      # Under the user row lock: the account must have no live Google link and
      # the Google subject must not be linked to anyone (AlreadyLinked); the
      # partial unique indexes (one live link per subject, one per user and
      # provider) are the final guard against a concurrent link (the caller
      # sees ActiveRecord::RecordNotUnique). An optional guard block re-checks
      # the caller's own conditions on the locked user (raise Refused). The
      # audit entry is fail-closed (log_audit!): no link without its record.
      # A link never replaces or moves an existing one.
      class LinkRecord
        include AuditLoggable

        AlreadyLinked = Class.new(StandardError)
        Refused = Class.new(StandardError)

        AUDIT_ACTION = "external_identity_linked".freeze
        LINK_METHODS = %w[password_confirmed verified_email_match].freeze

        def create!(user_id:, claims:, now:, link_method:, signed_in: false)
          raise ArgumentError, "unknown link method" unless LINK_METHODS.include?(link_method)

          identity = nil
          User.transaction(requires_new: true) do
            user = User.lock.find(user_id)
            yield user if block_given?
            raise AlreadyLinked if ExternalIdentity.live.exists?(user_id: user.id, provider: PROVIDER)
            raise AlreadyLinked if ExternalIdentity.live.exists?(provider: PROVIDER, subject: claims.subject)

            identity = ExternalIdentity.create!(business_id: user.business_id, user: user, provider: PROVIDER,
                                                subject: claims.subject, email: claims.email, linked_at: now,
                                                last_sign_in_at: signed_in ? now : nil)
            log_audit!(actor: user, auditable: identity, action: AUDIT_ACTION,
                       changes:  { provider: [ nil, PROVIDER ] },
                       metadata: { provider: PROVIDER, external_identity_id: identity.id, user_id: user.id,
                                   email: claims.email, link_method: link_method }.compact)
          end
          identity
        end
      end
    end
  end
end
