module OrganizationAccess
  module Identity
    module Google
      # Resolves a verified Google ID token to a WorkPulse user
      # (docs/architecture/google_sign_in.md §7; docs/architecture/authentication_modernization.md §6).
      # The caller then issues the existing WorkPulse session (Devise sign_in)
      # or API tokens (ApiTokens::Issuer) — Google is never the session
      # authority, and no one-time code is asked for.
      #
      #   1. the nonce must be live and unused; the token is verified
      #      (IdTokenVerifier) and the nonce consumed;
      #   2. a LIVE link for the Google subject → that account, if it may sign
      #      in (active, activated, same business);
      #   3. no link → AutoLink (verified, authoritative, exactly matching
      #      email; owner decision 2026-12-19).
      #
      # Errors: :invalid — one opaque answer for every token / nonce problem
      # (the reason goes to the log only); :unavailable — Google's keys cannot
      # be obtained. After a valid token only: :email_unverified, :no_account,
      # :account_inactive, :account_pending_activation, :account_unavailable,
      # :identity_conflict, :audit_failed (record: the account concerned, if any,
      # for next steps only). Never creates an account.
      class SignIn
        Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

        PURPOSE = "sign_in".freeze

        def initialize(verifier: IdTokenVerifier.new, auto_link: AutoLink.new)
          @verifier = verifier
          @auto_link = auto_link
        end

        def call(id_token:, nonce:, now: Time.current)
          return refuse(:nonce) unless Nonces.usable?(nonce: nonce, purpose: PURPOSE, now: now)

          verified = @verifier.call(id_token: id_token, nonce: nonce)
          return refuse(verified.error == :unavailable ? :unavailable : :token, error: verified.error) unless verified.ok?
          return refuse(:nonce) unless Nonces.consume!(nonce: nonce, purpose: PURPOSE, now: now)

          claims = verified.record
          identity = ExternalIdentity.live.includes(:user).find_by(provider: PROVIDER, subject: claims.subject)
          identity ? sign_in_linked(identity, now) : auto_link(claims, now)
        end

        private

        def sign_in_linked(identity, now)
          user = identity.user
          return refuse(:business_mismatch) unless user.present? && identity.business_id == user.business_id

          outcome = SignInEligibility.linked_outcome(user)
          return outcome_failure(outcome, :linked, account: user) unless outcome == :eligible

          ExternalIdentity.where(id: identity.id).update_all(last_sign_in_at: now)
          Result.new(ok: true, record: user)
        end

        def auto_link(claims, now)
          linked = @auto_link.call(claims: claims, now: now)
          return outcome_failure(linked.error, :auto_link, account: linked.record) unless linked.ok?

          Rails.logger.info({ event: "google_sign_in.auto_linked", user_id: linked.record.id }.to_json)
          Result.new(ok: true, record: linked.record)
        end

        # account: the account an account outcome concerns, so the caller can
        # tell which next steps its business offers; never rendered.
        def outcome_failure(error, path, account: nil)
          Rails.logger.info({ event: "google_sign_in.refused", reason: error, path: path }.to_json)
          Result.new(ok: false, error: error, record: account)
        end

        def refuse(reason, error: :invalid)
          Rails.logger.info({ event: "google_sign_in.refused", reason: reason }.to_json)
          Result.new(ok: false, error: error == :unavailable ? :unavailable : :invalid)
        end
      end
    end
  end
end
