module OrganizationAccess
  module Identity
    # Sign-in with a one-time code sent to a phone number, for the API only
    # (docs/architecture/phone_otp_sign_in.md §4–§9).
    #
    # Owner decision 2026-12-22 (§2.12): the phone is proven first, the account
    # is decided after.
    #
    #   start  — a complete E.164 number → a real code to that number whether or
    #            not an account holds it; a decoy only when no channel may
    #            deliver to the number (a property of the number). When exactly
    #            one eligible account holds it, the challenge is bound to that
    #            account and its three generations (§8.6.3); otherwise it is
    #            unbound and can never sign anyone in.
    #   resend — the Verification rules; a bound challenge that can no longer
    #            sign its account in answers alike and sends nothing.
    #   verify — code → single use. A bound challenge whose account is still
    #            eligible: the caller's block creates the session, inside the
    #            transaction that proved every condition still holds, and an
    #            unverified number becomes verified in that same transaction.
    #            Otherwise the outcome for the PROVEN number (§5.1):
    #            :no_account (join / create a workspace), :account_inactive,
    #            :account_pending_activation, :account_unavailable.
    #
    # Before a valid code nothing depends on the account: same answer, same
    # delivery, same work (§6, §15.3). After a code issued for a binding that
    # moved (§8.6.3), or an unbound code whose number now has an eligible
    # account, the answer is :invalid: a new code is needed.
    class PhoneSignIn
      PURPOSE       = "sign_in".freeze       # Verification purpose, shared with email sign-in
      TOKEN_PURPOSE = "phone_sign_in".freeze # its own challenge-token namespace (§4.6)
      E164          = /\A\+[1-9][0-9]{6,14}\z/
      LOCK_TIMEOUT  = "3s".freeze # SR-32: a waiting sign-in must not hold up a disable

      ACCOUNT_OUTCOMES = %i[no_account account_inactive account_pending_activation account_unavailable].freeze

      Result = Struct.new(:ok, :record, :error, :retry_after, keyword_init: true) { def ok? = ok }
      SignedIn = Data.define(:user, :issued)

      # The canonical E.164 form of a typed number, or nil (CG-011-D4: complete
      # E.164 input only; national, "00", spaced or non-ASCII forms are refused,
      # never guessed). A well-formed E.164 string is not always canonical:
      # "+2001012345678" (the trunk "0" kept after the country code) is the same
      # number as "+201012345678", and a string of the right shape may be no
      # valid number at all. Phonelib decides both, from the number alone, so
      # every number — held or not — takes the same path. The controller keys
      # its rate limits and CAPTCHA on this form, so formatting variants of one
      # number share one bucket.
      def self.canonical(phone)
        typed = phone.to_s.strip
        return nil unless typed.match?(E164)

        parsed = Phonelib.parse(typed)
        parsed.valid? ? parsed.e164 : nil
      end

      def start(phone:, channel: nil, locale: I18n.locale)
        number = self.class.canonical(phone)
        return failure(:invalid_destination) if number.nil?

        requested = channel.to_s.presence
        return failure(:invalid_channel) unless requested.nil? || Destination.channels_for_kind(:phone).include?(requested)

        chosen = Verification.preferred_channel(:phone, requested)
        return failure(:channel_unavailable) unless Messaging.available?(chosen)

        common = { purpose: PURPOSE, channel: chosen, destination: number, locale: locale,
                   supersede_key: AnonymousChallenge.lookup_key(number) }
        account = PhoneSignInAccounts.eligible_for(number)
        # Asked for every number, account or not (§6.1 symmetric work): only a
        # number no channel may deliver to gets a decoy.
        deliverable = Verification.deliverable?(chosen, number)
        return wrap(Verification.issue(**common, decoy: true)) unless deliverable
        return wrap(Verification.issue(**common)) if account.nil? # real code, unbound

        wrap Verification.issue(**common, subject: account.user, business_id: account.business.id,
                                          generations: account.generations)
      end

      def resend(public_id:, channel: nil)
        wrap Verification.resend(public_id: public_id.to_s, purpose: PURPOSE, channel: channel.presence,
                                 deliver: still_current?(public_id))
      end

      # Yields the user and the challenge's generations to the block that issues
      # the credential; its value is record.issued.
      def verify(public_id:, otp_code:, &issue)
        verified = Verification.verify(public_id: public_id.to_s, purpose: PURPOSE, otp_code: otp_code)
        return wrap(verified) unless verified.ok?

        outcome, signed_in, concerned = complete(verified.record, &issue)
        log(outcome, verified.record)
        return Result.new(ok: true, record: signed_in) if signed_in
        # The account (nil for no_account) rides along only so that the caller
        # can tell which next steps apply; it is never rendered.
        return Result.new(ok: false, error: outcome, record: concerned) if ACCOUNT_OUTCOMES.include?(outcome)

        failure(:invalid)
      rescue Verification::NotConsumable
        log(:not_consumable, verified.record)
        failure(:invalid)
      rescue ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked => e
        # Nothing was issued and the code is spent: the person asks for a new one.
        Rails.error.report(e, handled: true, severity: :warning, context: { flow: "phone_sign_in" })
        log(:lock_timeout, verified.record)
        failure(:invalid)
      end

      private

      # The second transaction (§8.6.3 T2). Locks in the one order every writer
      # uses: switch → business → user → challenge. Decisions use only the rows
      # locked here. The locks make the answer true at commit; a session is safe
      # without them too, because it carries the challenge's generations.
      #
      # An unbound proof (no eligible account at start) takes no account lock:
      # it can only lead to an outcome, never to a session.
      def complete(proof)
        User.transaction do
          User.connection.execute("SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'")
          bound = !proof.subject_id.nil?
          account = bound ? locked_account(proof) : nil
          if bound && !(account && generations_current?(account, proof.generations))
            Verification.cancel_proof!(proof, reason: "generation_changed")
            next [ :generation_changed, nil ]
          end

          number = Verification.consume!(proof, purpose: PURPOSE)
          if bound && may_sign_in?(account, number, proof)
            generations = promote!(account.user, proof.generations)
            next [ :signed_in, SignedIn.new(user: account.user, issued: yield(account.user, generations)) ]
          end

          outcome, candidate = PhoneSignInAccounts.outcome_for(number)
          # Eligible now but not bound to this code: never signed in by it.
          next [ :rebind_required, nil ] if outcome == :eligible

          [ outcome, nil, candidate&.user ]
        end
      end

      # §2.12 (final flow, owner 2026-12-22, point 6): the code proved the
      # number, so a legacy or unverified number becomes verified in the
      # transaction that issues the session (the user row is locked), as email
      # sign-in does. unverified → verified moves the user generation
      # (phone_trust_gained, §8.6.3), so the session carries the new value;
      # legacy → verified moves nothing (trust-transition table, §2.7).
      def promote!(user, generations)
        return generations if user.contact_verified?("phone_number")

        ContactTrust.mark_verified!(user, "phone_number")
        generations.merge(user_generation: User.where(id: user.id).pick(:phone_session_generation))
      end

      # Model.lock, never a hand-written FOR SHARE: Rails' query cache answers
      # the latter from memory.
      def locked_account(proof)
        switch   = PhoneSignInSwitch.lock("FOR SHARE").find_by(id: PhoneSignInSwitch::ROW_ID)
        business = switch && Business.lock("FOR SHARE").find_by(id: proof.business_id)
        user     = business && User.lock.find_by(id: proof.subject_id, business_id: business.id)
        return nil if user.nil?

        user.association(:business).target = business
        PhoneSignInAccounts::Candidate.new(user: user, business: business, switch: switch)
      end

      # Feature off, business inactive or any generation moved: nothing issued
      # before that moment is valid.
      def generations_current?(account, generations)
        Flags.phone_sign_in_on?(account.business, account.switch) && account.business.active? &&
          generations.values.all? && generations == account.generations
      end

      # §9: the whole rule again, and the proof is for the number the account
      # holds now.
      def may_sign_in?(account, number, proof)
        return false unless Destination.digest(number) == proof.destination_digest &&
                            PhoneSignInAccounts.eligible?(account, number)

        active = PhoneSignInAccounts.holders(number).select { |holder| holder.user.active? }
        active.map { |holder| holder.user.id } == [ account.user.id ]
      end

      # Same two queries for every challenge, bound or not. An unbound one (real
      # or decoy) has nothing that could end: a real one is delivered, a decoy
      # never is (Verification).
      def still_current?(public_id)
        bound   = Verification.binding_of(public_id: public_id, purpose: PURPOSE)
        account = PhoneSignInAccounts.find(bound&.subject_id)
        return true if bound && bound.subject_id.nil?

        !account.nil? && account.business.id == bound.business_id && generations_current?(account, bound.generations) &&
          account.user.active_for_authentication?
      end

      # No number, no code.
      def log(outcome, proof)
        Rails.logger.info({ event: "phone_sign_in.verified", outcome: outcome, user_id: proof.subject_id }.to_json)
      end

      def wrap(result) = Result.new(ok: result.ok?, record: result.record, error: result.error, retry_after: result.retry_after)
      def failure(error) = Result.new(ok: false, error: error)
    end
  end
end
