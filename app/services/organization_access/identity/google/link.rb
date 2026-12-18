module OrganizationAccess
  module Identity
    module Google
      # Links the signed-in user's account to a Google account
      # (docs/architecture/google_sign_in.md §8; G-2).
      #
      # Proof of control: an authenticated WorkPulse session (the caller) PLUS
      # the account's current password, PLUS a Google ID token carrying a link
      # nonce issued to this same user. Accounts are never linked by matching
      # email addresses; Google's email must be verified and is stored for
      # display only.
      #
      # Concurrency: under the user row lock, with the partial unique indexes
      # (one live link per Google subject, one per user and provider) as the
      # final guard — a lost race is the same :already_linked answer.
      # The audit entry is fail-closed (log_audit!): no link without its record.
      class Link
        include AuditLoggable

        Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }
        AlreadyLinked = Class.new(StandardError)

        PURPOSE = "link".freeze
        AUDIT_ACTION = "external_identity_linked".freeze

        def initialize(verifier: IdTokenVerifier.new)
          @verifier = verifier
        end

        def call(actor_id:, id_token:, nonce:, password:, now: Time.current)
          user = User.find(actor_id)
          return failure(:password_invalid) unless PasswordProof.valid?(user, password)
          return failure(:token_invalid) unless Nonces.usable?(nonce: nonce, purpose: PURPOSE, user: user, now: now)

          verified = @verifier.call(id_token: id_token, nonce: nonce)
          return failure(verified.error == :unavailable ? :unavailable : :token_invalid) unless verified.ok?

          claims = verified.record
          return failure(:email_unverified) unless claims.email_verified
          return failure(:token_invalid) unless Nonces.consume!(nonce: nonce, purpose: PURPOSE, user: user, now: now)

          Result.new(ok: true, record: link!(user.id, claims, now))
        rescue AlreadyLinked, ActiveRecord::RecordNotUnique
          failure(:already_linked)
        rescue AuditLoggable::AuditWriteFailed
          failure(:audit_failed)
        end

        private

        def link!(user_id, claims, now)
          identity = nil
          User.transaction(requires_new: true) do
            user = User.lock.find(user_id)
            raise AlreadyLinked if ExternalIdentity.live.exists?(user_id: user.id, provider: PROVIDER)
            raise AlreadyLinked if ExternalIdentity.live.exists?(provider: PROVIDER, subject: claims.subject)

            identity = ExternalIdentity.create!(business_id: user.business_id, user: user, provider: PROVIDER,
                                                subject: claims.subject, email: claims.email, linked_at: now)
            log_audit!(actor: user, auditable: identity, action: AUDIT_ACTION,
                       changes:  { provider: [ nil, PROVIDER ] },
                       metadata: { provider: PROVIDER, external_identity_id: identity.id, user_id: user.id,
                                   email: claims.email }.compact)
          end
          identity
        end

        def failure(error) = Result.new(ok: false, error: error)
      end
    end
  end
end
