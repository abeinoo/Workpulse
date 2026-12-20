module OrganizationAccess
  module Identity
    module Google
      # Automatic linking on a FIRST Google sign-in (owner-approved 2026-12-19,
      # superseding G-1 for this case; docs/architecture/authentication_modernization.md §6).
      #
      # Called by SignIn only after the ID token (signature, iss, aud, exp, sub,
      # nonce) was verified and its nonce consumed, and only when no live link
      # exists for the Google subject. Links the one WorkPulse account whose
      # email equals Google's email when ALL hold:
      #
      #   * email_verified is true (Google's claim, never the client's);
      #   * Google is authoritative for the address (Google.authoritative_email?);
      #   * exactly one account uses that address (case-insensitive; several
      #     case-variant matches refuse, never pick one);
      #   * the account may sign in (SignInEligibility: active, activated, and a
      #     trusted email contact);
      #   * the account has no live Google link and the subject is linked to
      #     no one (LinkRecord; never replaced, never moved);
      #   * the account never had a Google link that was removed: an owner who
      #     unlinked Google is never re-linked behind their back — they link
      #     again explicitly, with their password (Link).
      #
      # The conditions on the account are checked again under its row lock
      # (an email or status change in between refuses the link). A concurrent
      # first sign-in of the same Google account for the same user ends signed
      # in to that account; any other collision is :identity_conflict. The
      # link is audited fail-closed with link_method "verified_email_match".
      # Never creates an account or a workspace; the display name is never used.
      class AutoLink
        Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

        LINK_METHOD = "verified_email_match".freeze

        def call(claims:, now: Time.current)
          return failure(:email_unverified) unless claims.email_verified == true && claims.email.present?

          user = SignInEligibility.account_for_email(claims.email)
          return failure(:no_account) if user.nil?
          return failure(:account_unavailable) unless Google.authoritative_email?(claims)

          outcome = SignInEligibility.outcome(user)
          return Result.new(ok: false, error: outcome, record: user) unless outcome == :eligible
          return failure(:account_unavailable) if previously_unlinked?(user)

          LinkRecord.new.create!(user_id: user.id, claims: claims, now: now, link_method: LINK_METHOD,
                                 signed_in: true) do |locked|
            unless locked.email.to_s.downcase == claims.email && SignInEligibility.outcome(locked) == :eligible &&
                   !previously_unlinked?(locked) && SignInEligibility.account_for_email(claims.email)&.id == locked.id
              raise LinkRecord::Refused
            end
          end
          Result.new(ok: true, record: user.reload)
        rescue LinkRecord::AlreadyLinked, ActiveRecord::RecordNotUnique
          concurrent_same_link?(claims, user) ? Result.new(ok: true, record: user.reload) : failure(:identity_conflict)
        rescue LinkRecord::Refused, SignInEligibility::AmbiguousEmail
          failure(:account_unavailable)
        rescue AuditLoggable::AuditWriteFailed
          failure(:audit_failed)
        end

        private

        def previously_unlinked?(user)
          ExternalIdentity.where(user_id: user.id, provider: PROVIDER).where.not(unlinked_at: nil).exists?
        end

        # Another request linked this very Google account to this very user a
        # moment ago (two first sign-ins at once): that is the link we wanted.
        def concurrent_same_link?(claims, user)
          user.present? && ExternalIdentity.live.exists?(provider: PROVIDER, subject: claims.subject, user_id: user.id)
        end

        def failure(error) = Result.new(ok: false, error: error)
      end
    end
  end
end
