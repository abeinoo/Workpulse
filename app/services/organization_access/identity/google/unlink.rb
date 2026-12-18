module OrganizationAccess
  module Identity
    module Google
      # Removes the signed-in user's Google link (docs/architecture/google_sign_in.md §9; G-5).
      #
      # * Needs the account's current password — which also proves the account
      #   keeps a working sign-in method afterwards. Under the user row lock the
      #   account must still have a password and a login identifier (email or
      #   phone); otherwise the link stays (owner requirement 1, 2026-12-18).
      # * Soft: the row keeps unlinked_at / unlinked_by_id; the audit entry is
      #   fail-closed (log_audit!).
      # * Existing WorkPulse sessions and API tokens are NOT touched (owner
      #   requirement 2): they are bound to the password, not to Google, and
      #   "log out all devices" stays available.
      class Unlink
        include AuditLoggable

        Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }
        Refused = Class.new(StandardError) do
          attr_reader :reason

          def initialize(reason)
            @reason = reason
            super(reason.to_s)
          end
        end

        AUDIT_ACTION = "external_identity_unlinked".freeze

        def call(actor_id:, password:, now: Time.current)
          user = User.find(actor_id)
          return failure(:password_invalid) unless PasswordProof.valid?(user, password)

          Result.new(ok: true, record: unlink!(user.id, now))
        rescue Refused => e
          failure(e.reason)
        rescue AuditLoggable::AuditWriteFailed
          failure(:audit_failed)
        end

        private

        def unlink!(user_id, now)
          identity = nil
          User.transaction(requires_new: true) do
            user = User.lock.find(user_id)
            identity = ExternalIdentity.live.lock.find_by(user_id: user.id, provider: PROVIDER)
            raise Refused, :not_linked if identity.nil?
            raise Refused, :last_sign_in_method unless other_sign_in_method?(user)

            identity.update!(unlinked_at: now, unlinked_by: user)
            log_audit!(actor: user, auditable: identity, action: AUDIT_ACTION,
                       changes:  { unlinked_at: [ nil, now.iso8601 ] },
                       metadata: { provider: PROVIDER, external_identity_id: identity.id, user_id: user.id,
                                   email: identity.email }.compact)
          end
          identity
        end

        def other_sign_in_method?(user)
          user.encrypted_password.present? && (user.email.present? || user.phone_number.present?)
        end

        def failure(error) = Result.new(ok: false, error: error)
      end
    end
  end
end
