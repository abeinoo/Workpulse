module OrganizationAccess
  module Identity
    # Sign-in with a one-time code sent to a phone number, for the API only
    # (docs/architecture/phone_otp_sign_in.md §4–§9).
    #
    #   start  — a complete E.164 number → a real challenge when exactly one
    #            active, eligible account holds it, otherwise a decoy that
    #            behaves the same and never verifies.
    #   resend — the Verification rules; a challenge that can no longer sign
    #            anyone in answers alike and sends nothing.
    #   verify — code → the caller's block creates the session, inside the
    #            transaction that proved every condition still holds.
    #
    # A challenge is bound to three generations (switch, business, user). If any
    # of them moved since the start, the code is useless, even if everything was
    # switched back (§8.6.3).
    #
    # Errors are Verification's only. Every refusal after a correct code is
    # :invalid: phone sign-in never says anything about an account. It never
    # changes the trust state of the number either.
    class PhoneSignIn
      PURPOSE       = "sign_in".freeze       # Verification purpose, shared with email sign-in
      TOKEN_PURPOSE = "phone_sign_in".freeze # its own challenge-token namespace (§4.6)
      E164          = /\A\+[1-9][0-9]{6,14}\z/
      LOCK_TIMEOUT  = "3s".freeze # SR-32: a waiting sign-in must not hold up a disable

      Result = Struct.new(:ok, :record, :error, :retry_after, keyword_init: true) { def ok? = ok }
      SignedIn = Data.define(:user, :issued)

      def start(phone:, channel: nil, locale: I18n.locale)
        number = phone.to_s.strip
        return failure(:invalid_destination) unless number.match?(E164)

        requested = channel.to_s.presence
        return failure(:invalid_channel) unless requested.nil? || Destination.channels_for_kind(:phone).include?(requested)

        chosen = Verification.preferred_channel(:phone, requested)
        return failure(:channel_unavailable) unless Messaging.available?(chosen)

        common = { purpose: PURPOSE, channel: chosen, destination: number, locale: locale,
                   supersede_key: AnonymousChallenge.lookup_key(number) }
        account = PhoneSignInAccounts.eligible_for(number)
        # A number no channel may deliver to gets a decoy, so that deliverability
        # never reveals the account. Asked for every number, account or not
        # (§6.1 symmetric work; §15.3 measured the skipped check).
        deliverable = Verification.deliverable?(chosen, number)
        return wrap(Verification.issue(**common, decoy: true)) if account.nil? || !deliverable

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

        outcome, signed_in = complete(verified.record, &issue)
        log(outcome, verified.record)
        signed_in ? Result.new(ok: true, record: signed_in) : failure(:invalid)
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
      def complete(proof)
        User.transaction do
          User.connection.execute("SET LOCAL lock_timeout = '#{LOCK_TIMEOUT}'")
          account = locked_account(proof)
          unless account && generations_current?(account, proof.generations)
            Verification.cancel_proof!(proof, reason: "generation_changed")
            next [ :generation_changed, nil ]
          end

          number = Verification.consume!(proof, purpose: PURPOSE)
          next [ :not_eligible, nil ] unless may_sign_in?(account, number, proof)

          [ :signed_in, SignedIn.new(user: account.user, issued: yield(account.user, proof.generations)) ]
        end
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

      # Same two queries for a decoy, whose ids are nil.
      def still_current?(public_id)
        bound   = Verification.binding_of(public_id: public_id, purpose: PURPOSE)
        account = PhoneSignInAccounts.find(bound&.subject_id)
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
