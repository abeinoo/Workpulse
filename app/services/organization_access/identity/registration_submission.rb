module OrganizationAccess
  module Identity
    # Anonymous self-registration (OTP §9.5; D3, D7, D14), by either route:
    #
    # Through a business link (source "link"):
    #   start  — names + phone or email + channel → a one-time code to that
    #            contact (no account involved; the business comes only from
    #            the link, never from the request);
    #   verify — code → in one transaction: consume the proof, apply the
    #            one-open-request and 7-day reapply rules, create the request.
    #
    # Through the public business directory (source "directory", 2026-12-25):
    #   start_directory  — the business the directory id named + phone or email
    #                      + channel → a one-time code. The business is signed
    #                      into the challenge token (.directory_token), so it
    #                      cannot change between start and verify;
    #   verify_directory — the applicant's employee data and ID photos are
    #                      validated FIRST (no code attempt is spent on an
    #                      invalid form), then the code; then, in one
    #                      transaction, the request AND its profile are created
    #                      under the same rules as a link request.
    #
    # TEMPORARY (2026-12-25, while OTP delivery is not operational):
    # DIRECTORY_CONTACT_VERIFICATION is false, so the two directory steps above
    # are switched off and replaced by ONE step —
    #   submit_directory — the business the directory id named + the
    #                      applicant's employee data (phone required, email
    #                      optional) + both ID photos, validated, then the
    #                      request AND its profile created in one transaction,
    #                      with NO verified contact (verified_channel and
    #                      contact_verified_at stay NULL). Duplicates are
    #                      refused by the applicant's phone, national ID and
    #                      email (below). Approval never marks such a contact
    #                      verified; the account's own activation (an OTP to
    #                      that contact, unchanged) remains the only proof.
    # Setting it back to true restores the verified route and switches
    # submit_directory off. The link route is unaffected either way.
    #
    # Either way the answer is ALWAYS "submitted" (D7), also when no row was
    # created or the identifier already belongs to an account.
    class RegistrationSubmission
      PURPOSE = "registration".freeze
      NAME_MAX = 100
      DIRECTORY_TOKEN_PURPOSE = "otp_challenge:#{PURPOSE}:directory".freeze
      DIRECTORY_CONTACT_VERIFICATION = false
      # Serializes the duplicate checks of one business's directory submissions.
      DIRECTORY_LOCK = "SELECT pg_advisory_xact_lock(hashtext('registration_directory_submission'), ?)".freeze

      def self.directory_contact_verification? = DIRECTORY_CONTACT_VERIFICATION

      Result = Struct.new(:ok, :record, :error, :retry_after, keyword_init: true) { def ok? = ok }

      # Unchanged on 2026-12-27: account_activation still gates registration,
      # although approved applicants are now activated through an account
      # invitation (the switch no longer enables any activation step).
      def self.available?(business)
        Flags.enabled?(:registration, business: business) && Flags.enabled?(:account_activation, business: business)
      end

      def start(link:, first_name:, last_name:, identifier:, channel:, locale: I18n.locale)
        return failure(:link_invalid) unless link&.active?
        return failure(:unavailable) unless self.class.available?(link.business)
        return failure(:names_required) unless valid_name?(first_name) && valid_name?(last_name)

        issue_code(link.business, identifier, channel, locale)
      end

      # `business` comes from OrganizationAccess::BusinessDirectory.find (an
      # active business named by a signed directory id), never from free input.
      # Every directory step asks OrganizationAccess::JoinRequestIntake.accepting?
      # (the business's own decision + the platform's prerequisites); a business
      # that does not accept requests is refused as :not_accepting.
      def start_directory(business:, identifier:, channel:, locale: I18n.locale)
        return failure(:unavailable) unless self.class.directory_contact_verification?
        return failure(:not_accepting) unless JoinRequestIntake.accepting?(business)

        issue_code(business, identifier, channel, locale)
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

          create_unless_duplicate(locked_link.business_id, locked_link, destination, proof, first_name, last_name, ip_address)
        end
        Result.new(ok: true, record: :submitted)
      rescue Verification::NotConsumable
        failure(:invalid)
      end

      # `payload` is the verified directory token (.directory_payload): the
      # business, contact kind and contact digest fixed at start.
      # `profile_params` are the applicant's employee data and ID photos.
      def verify_directory(payload:, otp_code:, profile_params:, ip_address: nil)
        return failure(:unavailable) unless self.class.directory_contact_verification?

        business = Business.find_by(id: payload["business_id"])
        return failure(:not_found) unless business&.active?
        # Switched off after the code was sent: no new request.
        return failure(:not_accepting) unless JoinRequestIntake.accepting?(business)

        profile = build_profile(business, profile_params)
        return Result.new(ok: false, error: :profile_invalid, record: profile) unless profile_matches_contact?(profile, business, payload)

        verified = Verification.verify(public_id: payload["public_id"].to_s, purpose: PURPOSE, otp_code: otp_code)
        return wrap(verified) unless verified.ok?

        proof = verified.record
        return failure(:invalid) unless proof.business_id == business.id && proof.destination_digest == payload["contact_digest"]

        RegistrationRequest.transaction do
          destination = Verification.consume!(proof, purpose: PURPOSE)
          raise ActiveRecord::Rollback if destination.blank?

          first_name, last_name = profile.name_parts
          create_unless_duplicate(business.id, nil, destination, proof, first_name, last_name, ip_address, profile: profile)
        end
        Result.new(ok: true, record: :submitted)
      rescue Verification::NotConsumable
        failure(:invalid)
      end

      # The temporary unverified route (see the class comment). `business` comes
      # from OrganizationAccess::BusinessDirectory.find (a signed directory id of
      # an active business), never from free input; it is written once, here.
      def submit_directory(business:, profile_params:, ip_address: nil)
        return failure(:unavailable) if self.class.directory_contact_verification?
        return failure(:not_accepting) unless JoinRequestIntake.accepting?(business)

        profile = build_profile(business, profile_params)
        profile.valid?
        destination = Destination.canonical(profile.phone_number, business: business) if profile.phone_number.present?
        if profile.phone_number.present? && !profile.errors.include?(:phone_number) &&
           (destination.nil? || Destination.kind_of(destination) != :phone)
          profile.errors.add(:phone_number, :invalid)
        end
        return Result.new(ok: false, error: :profile_invalid, record: profile) if profile.errors.any?

        accepted = false
        RegistrationRequest.transaction do
          # Read the decision again under a share lock of the business row, so
          # a request is never created after a concurrent "off" has committed
          # (JoinRequestIntakeSetting writes under the row lock).
          raise ActiveRecord::Rollback unless JoinRequestIntake.accepting?(Business.lock("FOR SHARE").find_by(id: business.id))

          accepted = true
          RegistrationRequest.connection.execute(RegistrationRequest.sanitize_sql_array([ DIRECTORY_LOCK, business.id ]))
          create_unverified_unless_duplicate(business, destination, profile, ip_address)
        end
        return failure(:not_accepting) unless accepted

        Result.new(ok: true, record: :submitted)
      end

      # Validates the applicant's employee data and ID photos only — nothing is
      # stored and no code is involved. Lets the form report field errors
      # before the applicant reaches the code step.
      def validate_profile(business:, profile_params:)
        return failure(:not_accepting) unless JoinRequestIntake.accepting?(business)

        profile = build_profile(business, profile_params)
        # The ID photos are uploaded once, with the code; this step checks
        # only the fields the applicant can still edit here.
        profile.valid?
        %i[id_front id_back].each { |side| profile.errors.delete(side) } unless photos_given?(profile_params)
        profile.errors.empty? ? Result.new(ok: true, record: profile) : Result.new(ok: false, error: :profile_invalid, record: profile)
      end

      # The signed challenge token of a directory request: the challenge, the
      # business, and the kind and digest of the contact being verified. Read
      # back only by .directory_payload; the client can neither forge nor alter it.
      def self.directory_token(handle:, business:, identifier:)
        destination = Destination.canonical(identifier, business: business)
        verifier.generate({ "public_id" => handle.public_id, "business_id" => business.id,
                            "kind" => Destination.kind_of(destination).to_s,
                            "contact_digest" => Destination.digest(destination) },
                          purpose: DIRECTORY_TOKEN_PURPOSE, expires_in: Verification::Policy::CHALLENGE_LIFETIME)
      end

      def self.directory_payload(token)
        return nil if token.blank?

        verifier.verified(token.to_s, purpose: DIRECTORY_TOKEN_PURPOSE)
      rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError
        nil
      end

      def self.verifier = Rails.application.message_verifier("otp_registration_directory_challenge")

      private

      def issue_code(business, identifier, channel, locale)
        destination = Destination.canonical(identifier, business: business)
        return failure(:invalid_destination) if destination.nil?
        return failure(:invalid_channel) unless channel.blank? || Destination.channels_for_kind(Destination.kind_of(destination)).include?(channel.to_s)

        wrap Verification.issue(purpose: PURPOSE, channel: channel, destination: destination, locale: locale,
                                business_id: business.id)
      end

      def build_profile(business, params)
        attributes = params.to_h.symbolize_keys.slice(*RegistrationRequestProfile::PERMITTED)
        RegistrationRequestProfile.new(attributes).tap { |profile| profile.business = business }
      end

      def photos_given?(params)
        params.to_h.symbolize_keys.values_at(:id_front, :id_back).any?(&:present?)
      end

      # Valid employee data and, for a phone verification, the same phone
      # number as the one being verified — the account's login must be the
      # number the code proved.
      def profile_matches_contact?(profile, business, payload)
        return false unless profile.valid?
        return true unless payload["kind"] == "phone"

        canonical = Destination.canonical(profile.phone_number, business: business)
        return true if canonical && Destination.digest(canonical) == payload["contact_digest"]

        profile.errors.add(:phone_number, :verified_mismatch)
        false
      end

      def create_unless_duplicate(business_id, link, destination, proof, first_name, last_name, ip_address, profile: nil)
        digest = Destination.digest(destination)
        scope  = RegistrationRequest.where(business_id: business_id, contact_digest: digest)
        return if scope.pending_review.where("expires_at > ?", Time.current).exists?
        return if scope.where(status: "rejected").where("reviewed_at > ?", RegistrationRequest::REAPPLY_AFTER.ago).exists?

        email = Destination.kind_of(destination) == :email
        now = Time.current
        scope.pending_review.where("expires_at <= ?", now).update_all(status: "expired", updated_at: now)
        # Savepoint (audit L1): a concurrent identical submission's unique
        # violation rolls back only this insert, not the surrounding
        # transaction (the proof consumption stays committed).
        RegistrationRequest.transaction(requires_new: true) do
          request = create_request!(business_id, link, destination, digest, email, proof, first_name, last_name, ip_address, now)
          if profile
            profile.registration_request = request
            profile.save!
          end
        end
      rescue ActiveRecord::RecordNotUnique
        nil # a concurrent identical submission won; the answer is the same
      end

      # Without a verified contact the applicant's identifiers are all that tell
      # one person from another, so a submission is dropped (still "submitted",
      # D7) when, in this business, an open request already has the same phone,
      # national ID or email, or one with the same phone or national ID was
      # rejected less than REAPPLY_AFTER ago. Runs under DIRECTORY_LOCK; the
      # one-open-request-per-phone unique index stays the final guard.
      def create_unverified_unless_duplicate(business, destination, profile, ip_address)
        digest = Destination.digest(destination)
        now = Time.current
        requests = RegistrationRequest.where(business_id: business.id)
        requests.pending_review.where("expires_at <= ?", now).update_all(status: "expired", updated_at: now)

        open = requests.pending_review
        return if open.where(contact_digest: digest).exists?
        return if open.joins(:profile).where(registration_request_profiles: { national_id: profile.national_id }).exists?
        return if profile.email.present? && open.joins(:profile).where(registration_request_profiles: { email: profile.email }).exists?

        recently_rejected = requests.where(status: "rejected").where("reviewed_at > ?", RegistrationRequest::REAPPLY_AFTER.ago)
        return if recently_rejected.where(contact_digest: digest).exists?
        return if recently_rejected.joins(:profile).where(registration_request_profiles: { national_id: profile.national_id }).exists?

        first_name, last_name = profile.name_parts
        RegistrationRequest.transaction(requires_new: true) do
          request = RegistrationRequest.create!(
            business_id: business.id, source: "directory", status: "pending_review",
            first_name: first_name, last_name: last_name, phone_number: destination,
            contact_digest: digest, verified_channel: nil, contact_verified_at: nil,
            submitted_ip_digest: ip_address.presence && Digest::SHA256.hexdigest(ip_address.to_s),
            expires_at: now + RegistrationRequest::OPEN_TTL
          )
          profile.registration_request = request
          profile.save!
        end
      rescue ActiveRecord::RecordNotUnique
        nil # a concurrent identical submission won; the answer is the same
      end

      def create_request!(business_id, link, destination, digest, email, proof, first_name, last_name, ip_address, now)
        RegistrationRequest.create!(
          business_id: business_id, registration_link: link, source: link ? "link" : "directory", status: "pending_review",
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
