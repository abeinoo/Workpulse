module OrganizationAccess
  module Identity
    # Passwordless sign-in with a one-time code sent to an email address
    # (owner-approved 2026-12-19; docs/architecture/authentication_modernization.md §4).
    #
    #   start  — email → a real challenge to THAT address, whether or not an
    #            account uses it. No account is looked up, so the answer, the
    #            work done and its timing are the same for every address (no
    #            enumeration). Never creates an account.
    #   resend — the Verification resend rules (cooldowns, 3 resends).
    #   verify — code → in one transaction: consume the proof (single use, even
    #            when no sign-in follows), find the account by the PROVEN
    #            address and decide the outcome (SignInEligibility). An
    #            eligible account's email becomes "verified". The caller then
    #            issues the existing cookie session or API tokens.
    #
    # Errors: Verification's (:invalid, :expired, :locked, :not_found,
    # :cooldown, :resend_limit, :channel_unavailable, :invalid_destination) and,
    # after a valid code only, :no_account, :account_inactive,
    # :account_pending_activation, :account_unavailable (record: the account, for
    # next steps only).
    class EmailSignIn
      PURPOSE = "sign_in".freeze
      CHANNEL = "email".freeze
      MAX_EMAIL_LENGTH = 254
      ACCOUNT_OUTCOMES = %i[no_account account_inactive account_pending_activation account_unavailable].freeze

      Result = Struct.new(:ok, :record, :error, :retry_after, keyword_init: true) { def ok? = ok }

      def start(email:, locale: I18n.locale)
        canonical = Destination.email(email)
        return failure(:invalid_destination) if canonical.nil? || canonical.length > MAX_EMAIL_LENGTH

        wrap Verification.issue(purpose: PURPOSE, channel: CHANNEL, destination: canonical, locale: locale,
                                supersede_key: "email:#{canonical}")
      end

      def resend(public_id:)
        wrap Verification.resend(public_id: public_id.to_s, purpose: PURPOSE, channel: CHANNEL)
      end

      def verify(public_id:, otp_code:)
        verified = Verification.verify(public_id: public_id.to_s, purpose: PURPOSE, otp_code: otp_code)
        return wrap(verified) unless verified.ok?

        user = nil
        outcome = nil
        User.transaction do
          email = Verification.consume!(verified.record, purpose: PURPOSE)
          found, ambiguous = matching_account(email)
          user = found && User.lock.find(found.id)
          outcome = if ambiguous then :account_unavailable
          elsif user then SignInEligibility.outcome(user)
          else :no_account
          end
          ContactTrust.mark_verified!(user, "email") if outcome == :eligible && !user.contact_verified?("email")
        end
        Rails.logger.info({ event: "email_sign_in.verified", outcome: outcome, user_id: user&.id }.to_json)
        return Result.new(ok: true, record: user) if outcome == :eligible

        # The account (nil for no_account) rides along on a refusal only so the
        # caller can tell which next steps its business offers; it is never rendered.
        Result.new(ok: false, error: outcome, record: user)
      rescue Verification::NotConsumable
        failure(:invalid)
      end

      private

      # [account, false], [nil, false] for none, or [nil, true] when several
      # accounts match (the proof is still consumed: the code was used).
      def matching_account(email)
        [ SignInEligibility.account_for_email(email), false ]
      rescue SignInEligibility::AmbiguousEmail
        [ nil, true ]
      end

      def wrap(result) = Result.new(ok: result.ok?, record: result.record, error: result.error, retry_after: result.retry_after)
      def failure(error) = Result.new(ok: false, error: error)
    end
  end
end
