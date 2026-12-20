module OrganizationAccess
  module Identity
    module Google
      # Links the signed-in user's account to a Google account
      # (docs/architecture/google_sign_in.md §8; G-2).
      #
      # Proof of control: an authenticated WorkPulse session (the caller) PLUS
      # the account's current password, PLUS a Google ID token carrying a link
      # nonce issued to this same user. This explicit link does not use email
      # matching (that is AutoLink, on a first Google sign-in); Google's email
      # must be verified and is stored for display only.
      #
      # The row and its fail-closed audit entry are written by LinkRecord
      # (row lock + partial unique indexes); a lost race is the same
      # :already_linked answer.
      class Link
        Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

        PURPOSE = "link".freeze
        LINK_METHOD = "password_confirmed".freeze
        AUDIT_ACTION = LinkRecord::AUDIT_ACTION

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

          identity = LinkRecord.new.create!(user_id: user.id, claims: claims, now: now, link_method: LINK_METHOD)
          Result.new(ok: true, record: identity)
        rescue LinkRecord::AlreadyLinked, ActiveRecord::RecordNotUnique
          failure(:already_linked)
        rescue AuditLoggable::AuditWriteFailed
          failure(:audit_failed)
        end

        private

        def failure(error) = Result.new(ok: false, error: error)
      end
    end
  end
end
