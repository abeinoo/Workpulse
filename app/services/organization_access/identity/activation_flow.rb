module OrganizationAccess
  module Identity
    # First-time activation of a pre-created, passwordless account by one-time
    # code (OTP §9.1; D1, D5, D9).
    #
    #   start    — identifier + channel → challenge (real when eligible, decoy
    #              otherwise; same answer either way);
    #   verify   — code → in one transaction: lock the user, consume the proof,
    #              re-check eligibility and that the proof matches the CURRENT
    #              stored contact, mark that contact verified → activation grant;
    #   complete — grant + password → password set under the row lock, audited;
    #              the caller signs the user in (D9).
    #
    # Eligible: active, no password yet, the business's account_activation
    # flow on (live channel), and the typed identifier is a stored contact.
    class ActivationFlow
      include AuditLoggable

      PURPOSE = "account_activation".freeze
      GRANT   = :account_activation

      Result = Struct.new(:ok, :record, :error, :retry_after, keyword_init: true) { def ok? = ok }

      def self.eligible?(user)
        user.present? && user.active? && user.pending_activation? &&
          Flags.enabled?(:account_activation, business: user.business)
      end

      def start(identifier:, channel:, locale: I18n.locale)
        account = AccountLookup.find(identifier)
        account = nil unless self.class.eligible?(account)
        wrap AnonymousChallenge.issue(identifier: identifier, channel: channel, purpose: PURPOSE,
                                      locale: locale, account: account)
      end

      def resend(public_id:, channel: nil)
        wrap Verification.resend(public_id: public_id.to_s, purpose: PURPOSE, channel: channel)
      end

      # Read-only; the same answer for real and decoy challenges (Verification.status).
      def status(public_id:)
        wrap Verification.status(public_id: public_id.to_s, purpose: PURPOSE)
      end

      def verify(public_id:, otp_code:)
        verified = Verification.verify(public_id: public_id.to_s, purpose: PURPOSE, otp_code: otp_code)
        return wrap(verified) unless verified.ok?

        proof = verified.record
        user = nil
        User.transaction do
          user = User.lock.find_by(id: proof.subject_id) if proof.subject_type == "User"
          Verification.consume!(proof, purpose: PURPOSE)
          kind = user && proven_kind(user, proof)
          raise Verification::NotConsumable, "no longer eligible" unless kind && self.class.eligible?(user)

          ContactTrust.mark_verified!(user, kind)
        end
        Result.new(ok: true, record: user.reload.generate_token_for(GRANT))
      rescue Verification::NotConsumable
        failure(:invalid)
      end

      # Sets the password. Password rules are checked first on a throwaway
      # record, so their errors never depend on the account.
      def complete(grant:, password:, password_confirmation:, ip_address: nil)
        errors = password_errors(password, password_confirmation)
        return Result.new(ok: false, error: :password_invalid, record: errors) if errors.any?

        candidate = User.find_by_token_for(GRANT, grant.to_s)
        return failure(:grant_invalid) if candidate.nil?

        activated = nil
        candidate.with_lock do
          raise ActiveRecord::Rollback unless self.class.eligible?(candidate)

          candidate.password = password
          candidate.password_confirmation = password_confirmation
          candidate.save!
          log_audit!(actor: candidate, auditable: candidate, action: "account_activated",
                     changes:  { registration_status: %w[pending_registration registered] },
                     metadata: { method: "otp", ip_address: ip_address }.compact)
          activated = candidate
        end
        activated ? Result.new(ok: true, record: activated) : failure(:grant_invalid)
      rescue ActiveRecord::RecordInvalid, AuditLoggable::AuditWriteFailed
        failure(:grant_invalid)
      end

      private

      def proven_kind(user, proof)
        User::CONTACT_KINDS.find do |kind|
          value = user.public_send(kind)
          next false if value.blank?

          canonical = Destination.canonical(value, business: user.business)
          canonical && Destination.digest(canonical) == proof.destination_digest
        end
      end

      def password_errors(password, confirmation)
        probe = User.new(password: password.to_s, password_confirmation: confirmation.to_s)
        probe.validate
        probe.errors.add(:password, :blank) if password.blank?
        (probe.errors.full_messages_for(:password) + probe.errors.full_messages_for(:password_confirmation)).uniq
      end

      def wrap(result) = Result.new(ok: result.ok?, record: result.record, error: result.error, retry_after: result.retry_after)
      def failure(error) = Result.new(ok: false, error: error)
    end
  end
end
