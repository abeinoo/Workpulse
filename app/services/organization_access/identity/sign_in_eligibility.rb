module OrganizationAccess
  module Identity
    # Whether an account found through a VERIFIED email address may be signed
    # in (email one-time code, first Google sign-in with automatic linking;
    # docs/architecture/authentication_modernization.md §5). Read-only.
    #
    #   :eligible                    — sign in;
    #   :account_inactive            — deactivated (Devise active_for_authentication?);
    #   :account_pending_activation  — no password yet: activation comes first
    #                                  (OTP §9.1), never a sign-in;
    #   :account_unavailable         — the account's stored email is not a
    #                                  trusted contact (D2: only a legacy or a
    #                                  verified contact may give access to an
    #                                  account someone already uses; an
    #                                  "unverified" email typed by an
    #                                  administrator might belong to someone else).
    #
    # The caller has already proved control of the email, so these outcomes
    # disclose nothing the caller could not learn otherwise.
    module SignInEligibility
      OUTCOMES = %i[eligible account_inactive account_pending_activation account_unavailable].freeze

      # More than one account matches an email case-insensitively. Emails are
      # unique and lower-cased by the model, so this can only come from a write
      # outside it (e.g. a legacy row); callers answer :account_unavailable and
      # never pick one of them. Raised, not returned, so a caller that forgets
      # it fails closed instead of selecting an account.
      class AmbiguousEmail < StandardError; end

      module_function

      def outcome(user)
        return :account_inactive unless user.active_for_authentication?
        return :account_pending_activation if user.pending_activation?
        return :account_unavailable unless user.contact_recoverable?("email")

        :eligible
      end

      # A linked external identity is already proof of who the person is; only
      # the account's own state decides.
      def linked_outcome(user)
        return :account_inactive unless user.active_for_authentication?
        return :account_pending_activation if user.pending_activation?

        :eligible
      end

      # The one account an email address belongs to, compared
      # case-insensitively like every login lookup; nil when none. Raises
      # AmbiguousEmail when more than one matches — never the first of them.
      def account_for_email(canonical_email)
        return nil if canonical_email.blank?

        matches = User.where("LOWER(email) = ?", canonical_email.to_s.downcase).limit(2).to_a
        raise AmbiguousEmail, "more than one account matches the email" if matches.size > 1

        matches.first
      end
    end
  end
end
