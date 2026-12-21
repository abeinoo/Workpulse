module OrganizationAccess
  module Identity
    # Anonymous self-registration through a business link (OTP §9.5; D3, D7, D14).
    #
    #   start  — names + phone or email + channel → a one-time code to that
    #            contact (no account involved; the business comes only from
    #            the link, never from the request);
    #   verify — code → in one transaction: consume the proof, apply the
    #            one-open-request and 7-day reapply rules, create the request.
    #            The answer is ALWAYS "submitted" (D7), also when no row was
    #            created or the identifier already belongs to an account.
    class RegistrationSubmission
      PURPOSE = "registration".freeze
      NAME_MAX = 100

      Result = Struct.new(:ok, :record, :error, :retry_after, keyword_init: true) { def ok? = ok }

      def self.available?(business)
        Flags.enabled?(:registration, business: business) && Flags.enabled?(:account_activation, business: business)
      end

      def start(link:, first_name:, last_name:, identifier:, channel:, locale: I18n.locale)
        return failure(:link_invalid) unless link&.active?
        return failure(:unavailable) unless self.class.available?(link.business)
        return failure(:names_required) unless valid_name?(first_name) && valid_name?(last_name)

        destination = Destination.canonical(identifier, business: link.business)
        return failure(:invalid_destination) if destination.nil?
        return failure(:invalid_channel) unless channel.blank? || Destination.channels_for_kind(Destination.kind_of(destination)).include?(channel.to_s)

        wrap Verification.issue(purpose: PURPOSE, channel: channel, destination: destination, locale: locale,
                                business_id: link.business_id)
      end

      def resend(public_id:, channel: nil)
        wrap Verification.resend(public_id: public_id.to_s, purpose: PURPOSE, channel: channel)
      end

      # Read-only (Verification.status).
      def status(public_id:)
        wrap Verification.status(public_id: public_id.to_s, purpose: PURPOSE)
      end

      def verify(link:, public_id:, otp_code:, first_name:, last_name:, ip_address: nil)
        return failure(:link_invalid) unless link&.active?

        verified = Verification.verify(public_id: public_id.to_s, purpose: PURPOSE, otp_code: otp_code)
        return wrap(verified) unless verified.ok?

        proof = verified.record
        return failure(:invalid) unless proof.business_id == link.business_id

        RegistrationRequest.transaction do
          locked_link = BusinessRegistrationLink.lock.find(link.id)
          destination = Verification.consume!(proof, purpose: PURPOSE)
          raise ActiveRecord::Rollback unless locked_link.active? && destination.present?

          create_unless_duplicate(locked_link, destination, proof, first_name, last_name, ip_address)
        end
        Result.new(ok: true, record: :submitted)
      rescue Verification::NotConsumable
        failure(:invalid)
      end

      private

      def create_unless_duplicate(link, destination, proof, first_name, last_name, ip_address)
        digest = Destination.digest(destination)
        scope  = RegistrationRequest.where(business_id: link.business_id, contact_digest: digest)
        return if scope.pending_review.where("expires_at > ?", Time.current).exists?
        return if scope.where(status: "rejected").where("reviewed_at > ?", RegistrationRequest::REAPPLY_AFTER.ago).exists?

        email = Destination.kind_of(destination) == :email
        now = Time.current
        scope.pending_review.where("expires_at <= ?", now).update_all(status: "expired", updated_at: now)
        # Savepoint (audit L1): a concurrent identical submission's unique
        # violation rolls back only this insert, not the surrounding
        # transaction (the proof consumption stays committed).
        RegistrationRequest.transaction(requires_new: true) { create_request!(link, destination, digest, email, proof, first_name, last_name, ip_address, now) }
      rescue ActiveRecord::RecordNotUnique
        nil # a concurrent identical submission won; the answer is the same
      end

      def create_request!(link, destination, digest, email, proof, first_name, last_name, ip_address, now)
        RegistrationRequest.create!(
          business_id: link.business_id, registration_link: link, status: "pending_review",
          first_name: first_name.to_s.strip, last_name: last_name.to_s.strip,
          phone_number: email ? nil : destination, email: email ? destination : nil,
          contact_digest: digest, verified_channel: proof.channel, contact_verified_at: now,
          submitted_ip_digest: ip_address.presence && Digest::SHA256.hexdigest(ip_address.to_s),
          expires_at: now + RegistrationRequest::OPEN_TTL
        )
      end

      def valid_name?(value) = value.to_s.strip.length.between?(1, NAME_MAX)

      def wrap(result) = Result.new(ok: result.ok?, record: result.record, error: result.error, retry_after: result.retry_after)
      def failure(error) = Result.new(ok: false, error: error)
    end
  end
end
