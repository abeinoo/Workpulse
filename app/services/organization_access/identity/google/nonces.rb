module OrganizationAccess
  module Identity
    module Google
      # Single-use OIDC nonces (replay protection; docs/architecture/google_sign_in.md §6).
      #
      # The client asks for a nonce, passes it to Google, and returns it with
      # the ID token; Google signs it into the token's `nonce` claim. A nonce is
      # valid for 10 minutes, for one purpose, and once: consumption is one
      # conditional UPDATE, so of two concurrent uses exactly one succeeds. A
      # link nonce is bound to the user who requested it, so a nonce issued to
      # one account cannot be used to link another. Only keyed digests are
      # stored; expired rows are purged in small batches on issue.
      module Nonces
        TTL = 10.minutes
        MAX_LENGTH = 128
        PURGE_AFTER = 1.hour
        PURGE_BATCH = 500

        Issued = Data.define(:nonce, :expires_at)

        module_function

        def issue!(purpose:, user: nil, now: Time.current)
          user_binding = binding_for(purpose, user)
          purge_expired(now)
          nonce = SecureRandom.urlsafe_base64(32)
          ExternalIdentityNonce.create!(nonce_digest: Google.digest("nonce", nonce), purpose: purpose,
                                        user_binding: user_binding, expires_at: now + TTL, created_at: now)
          Issued.new(nonce: nonce, expires_at: now + TTL)
        end

        # Live, unconsumed and issued for this purpose (and user) — checked
        # before the ID token is verified, so a bad nonce costs no key fetch.
        def usable?(nonce:, purpose:, user: nil, now: Time.current)
          scope_for(nonce, purpose, user, now)&.exists? || false
        end

        # Marks the nonce used; true for exactly one caller.
        def consume!(nonce:, purpose:, user: nil, now: Time.current)
          scope = scope_for(nonce, purpose, user, now)
          return false if scope.nil?

          scope.update_all(consumed_at: now) == 1
        end

        def scope_for(nonce, purpose, user, now)
          nonce = nonce.to_s
          return nil if nonce.empty? || nonce.length > MAX_LENGTH
          return nil unless ExternalIdentityNonce::PURPOSES.include?(purpose.to_s)
          return nil if purpose.to_s == "link" && user.nil?

          ExternalIdentityNonce.where(nonce_digest: Google.digest("nonce", nonce), purpose: purpose.to_s,
                                      user_binding: purpose.to_s == "link" ? binding_digest(user) : nil, consumed_at: nil)
                               .where("expires_at > ?", now)
        end

        def binding_for(purpose, user)
          purpose = purpose.to_s
          raise ArgumentError, "unknown nonce purpose" unless ExternalIdentityNonce::PURPOSES.include?(purpose)
          raise ArgumentError, "a link nonce needs its user" if purpose == "link" && user.nil?
          raise ArgumentError, "a sign-in nonce has no user" if purpose == "sign_in" && user

          purpose == "link" ? binding_digest(user) : nil
        end

        def binding_digest(user) = Google.digest("link-binding", user.id)

        def purge_expired(now)
          ids = ExternalIdentityNonce.where("expires_at < ?", now - PURGE_AFTER).limit(PURGE_BATCH).pluck(:id)
          ExternalIdentityNonce.where(id: ids).delete_all if ids.any?
        end
      end
    end
  end
end
