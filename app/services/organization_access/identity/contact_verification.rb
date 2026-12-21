module OrganizationAccess
  module Identity
    # Signed-in verification of a stored login contact (OTP §9.3).
    #
    #   start   — a code to the user's own stored phone or email;
    #   confirm — verify, then in one transaction: lock the user, consume the
    #             proof, re-check that it still proves the CURRENT value of that
    #             contact (§10.3 backstop), mark it verified, audit.
    #   resend  — another code / channel switch (D8).
    class ContactVerification
      include AuditLoggable

      PURPOSE = "contact_verification".freeze

      Result = Struct.new(:ok, :record, :error, :retry_after, keyword_init: true) { def ok? = ok }

      def self.start(...)   = new.start(...)
      def self.confirm(...) = new.confirm(...)
      def self.resend(...)  = new.resend(...)
      def self.status(...)  = new.status(...)

      def start(user:, kind:, channel:, locale: I18n.locale)
        kind = kind.to_s
        return failure(:unavailable) unless Flags.enabled?(:contact_verification, business: user.business)
        return failure(:invalid_kind) unless User::CONTACT_KINDS.include?(kind)
        return failure(:blank_contact) if user.public_send(kind).blank?
        return failure(:already_verified) if user.contact_verified?(kind)

        destination = Destination.canonical(user.public_send(kind), business: user.business)
        return failure(:undeliverable) if destination.nil?
        return failure(:invalid_channel) unless channel.blank? || Destination.channels_for_kind(Destination.kind_of(destination)).include?(channel.to_s)

        wrap Verification.issue(purpose: PURPOSE, channel: channel, destination: destination, locale: locale,
                                subject: user, business_id: user.business_id)
      end

      def resend(user:, public_id:, channel: nil)
        return failure(:not_found) unless owned?(user, public_id)

        wrap Verification.resend(public_id: public_id, purpose: PURPOSE, channel: channel)
      end

      # Read-only; another user's challenge answers :not_found (Verification.status).
      def status(user:, public_id:)
        return failure(:not_found) unless owned?(user, public_id)

        wrap Verification.status(public_id: public_id, purpose: PURPOSE)
      end

      def confirm(user:, public_id:, otp_code:)
        return failure(:not_found) unless owned?(user, public_id)

        verified = Verification.verify(public_id: public_id, purpose: PURPOSE, otp_code: otp_code)
        return wrap(verified) unless verified.ok?

        proof = verified.record
        kind = nil
        User.transaction do
          locked = User.lock.find(user.id)
          Verification.consume!(proof, purpose: PURPOSE)
          kind = proven_kind(locked, proof)
          raise Verification::NotConsumable, "proof no longer matches a current contact" if kind.nil? || !locked.active?

          ContactTrust.mark_verified!(locked, kind)
          log_audit!(actor: locked, auditable: locked, action: "contact_verified",
                     metadata: { kind: kind, channel: proof.channel, challenge: proof.public_id })
        end
        Result.new(ok: true, record: kind)
      rescue Verification::NotConsumable, AuditLoggable::AuditWriteFailed
        failure(:invalid)
      end

      private

      def owned?(user, public_id)
        public_id.present? && Verification.issued_to?(public_id: public_id, purpose: PURPOSE, subject: user)
      end

      # The stored contact whose current canonical value the proof was issued to.
      def proven_kind(user, proof)
        return nil unless proof.subject_type == "User" && proof.subject_id == user.id

        User::CONTACT_KINDS.find do |kind|
          value = user.public_send(kind)
          next false if value.blank?

          canonical = Destination.canonical(value, business: user.business)
          canonical && Destination.digest(canonical) == proof.destination_digest
        end
      end

      def wrap(result)
        Result.new(ok: result.ok?, record: result.record, error: result.error, retry_after: result.retry_after)
      end

      def failure(error) = Result.new(ok: false, error: error)
    end
  end
end
