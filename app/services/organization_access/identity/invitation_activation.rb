module OrganizationAccess
  module Identity
    # The employee's side of an account invitation (owner-approved 2026-12-27;
    # docs/architecture/account_invitations.md). Each state is its own step and
    # none of them implies the next:
    #
    #   open          — token → what the activation page may show (business,
    #                   first name, masked contacts, available methods). Records
    #                   the first opening; never activates and never verifies.
    #   verification  — the holder proves the email STORED on the account when
    #                   the invitation was issued:
    #                     start_email_code / resend_email_code / verify_email_code
    #                       — a one-time code to that address only (no address
    #                         is ever read from the request);
    #                     verify_google
    #                       — a verified Google ID token whose verified,
    #                         authoritative email equals that address exactly.
    #                   Success (under the user and invitation row locks) marks
    #                   the email verified and returns a 10-minute activation
    #                   grant bound to this invitation, user, business and purpose.
    #   activate      — token + grant → in one transaction under the user and
    #                   invitation row locks: every rule checked again, the
    #                   invitation used (single use) and users.activated_at set,
    #                   audited fail-closed. Returns the account; signing in is
    #                   the caller's separate step.
    #
    # Rules checked at EVERY step (#eligible?): the invitation is unused,
    # unrevoked and unexpired; the account is in the invitation's business, the
    # business is active, the account is active and still pending activation;
    # and the account still stores exactly the email and phone it stored when
    # the invitation was issued. Every failure of these rules is one answer
    # (:invalid) that says nothing about the account.
    #
    # Phone-only accounts: no method is available until phone verification
    # exists again; the invitation stays unused and the account pending.
    # Password login is not part of this flow. Never creates an account or a
    # Google link (the existing auto-link links Google at a later sign-in).
    class InvitationActivation
      include AuditLoggable

      # The retired one-time-code activation flow's purpose; codes for
      # invitations are the only ones issued under it now.
      PURPOSE = "account_activation".freeze
      GRANT_PURPOSE = "account_invitation_activation".freeze
      GRANT_LIFETIME = Verification::Policy::GRANT_LIFETIME
      GOOGLE_NONCE_PURPOSE = "sign_in".freeze

      Result = Struct.new(:ok, :record, :error, :retry_after, keyword_init: true) { def ok? = ok }
      Preview = Data.define(:business_name, :first_name, :expires_at, :email_hint, :phone_hint, :methods,
                            :phone_verification, :contact_verified)
      Grant = Data.define(:token, :expires_at, :verification_method)

      class Refused < StandardError; end

      def initialize(google_verifier: nil)
        @google_verifier = google_verifier
      end

      # --- open ---------------------------------------------------------------

      def open(token:, now: Time.current)
        invitation, user = usable(token, now)
        return invalid if invitation.nil?

        AccountInvitation.where(id: invitation.id, opened_at: nil).update_all(opened_at: now, updated_at: now)
        success(Preview.new(business_name: user.business.name, first_name: user.first_name.to_s,
                            expires_at: invitation.expires_at, email_hint: email_hint(user.email),
                            phone_hint: phone_hint(user.phone_number), methods: methods_for(user),
                            phone_verification: user.phone_number.present? ? "unavailable" : nil,
                            contact_verified: invitation.contact_verified?))
      end

      # --- verification: email one-time code ---------------------------------

      def start_email_code(token:, locale: I18n.locale, now: Time.current)
        invitation, user = usable(token, now)
        return invalid if invitation.nil?
        return failure(:method_unavailable) unless email_code_available?(user)

        destination = Destination.email(user.email)
        return failure(:method_unavailable) if destination.nil?

        issued = Verification.issue(purpose: PURPOSE, channel: "email", destination: destination, locale: locale,
                                    subject: user, business_id: user.business_id,
                                    supersede_key: "account_invitation:#{invitation.id}")
        return wrap(issued) unless issued.ok?

        AccountInvitation.where(id: invitation.id)
                         .update_all(email_challenge_digest: AccountInvitation.digest(:challenge, issued.record.public_id), updated_at: now)
        wrap(issued)
      end

      def resend_email_code(token:, public_id:, now: Time.current)
        invitation, = usable(token, now)
        return invalid if invitation.nil? || !bound_challenge?(invitation, public_id)

        wrap Verification.resend(public_id: public_id.to_s, purpose: PURPOSE, channel: "email")
      end

      def verify_email_code(token:, public_id:, otp_code:, now: Time.current)
        invitation, = usable(token, now)
        return invalid if invitation.nil? || !bound_challenge?(invitation, public_id)

        verified = Verification.verify(public_id: public_id.to_s, purpose: PURPOSE, otp_code: otp_code)
        return wrap(verified) unless verified.ok?

        proof = verified.record
        locked_verification(invitation.id, now) do |locked, user|
          Verification.consume!(proof, purpose: PURPOSE)
          refuse! unless challenge_matches?(locked, proof.public_id) && proof.subject_type == "User" &&
                         proof.subject_id == user.id && proof.business_id == user.business_id &&
                         proof.destination_digest == Destination.digest(Destination.email(user.email))
          "email_code"
        end
      rescue Verification::NotConsumable
        invalid
      end

      # --- verification: Google ----------------------------------------------

      def verify_google(token:, id_token:, nonce:, now: Time.current)
        invitation, user = usable(token, now)
        return invalid if invitation.nil?
        return failure(:method_unavailable) unless google_available?(user)
        return failure(:google_invalid) unless Google::Nonces.usable?(nonce: nonce, purpose: GOOGLE_NONCE_PURPOSE, now: now)

        checked = google_verifier.call(id_token: id_token, nonce: nonce)
        return failure(checked.error == :unavailable ? :google_unavailable : :google_invalid) unless checked.ok?
        return failure(:google_invalid) unless Google::Nonces.consume!(nonce: nonce, purpose: GOOGLE_NONCE_PURPOSE, now: now)

        claims = checked.record
        return failure(:google_mismatch) unless google_matches?(claims, user)

        locked_verification(invitation.id, now) do |_locked, locked_user|
          refuse! unless google_matches?(claims, locked_user)
          "google"
        end
      end

      # --- activate -----------------------------------------------------------

      def activate(token:, grant:, ip_address: nil, now: Time.current)
        invitation = AccountInvitation.find_by_token(token)
        return invalid if invitation.nil? || grant.blank?

        activated = nil
        User.transaction do
          user = User.lock.find_by(id: invitation.user_id, business_id: invitation.business_id)
          locked = AccountInvitation.lock.find(invitation.id)
          refuse! unless user && eligible?(locked, user, now) && locked.contact_verified? &&
                         user.contact_verified?("email") && grant_matches?(locked, user, grant, now)

          user.update_columns(activated_at: now, updated_at: now)
          locked.update_columns(used_at: now, grant_digest: nil, grant_expires_at: nil, updated_at: now)
          log_audit!(actor: user, auditable: user, action: "account_activated",
                     changes:  { registration_status: %w[pending_activation activated] },
                     metadata: { method: "invitation", verification_method: locked.verification_method,
                                 invitation_id: locked.id, ip_address: ip_address }.compact)
          activated = user
        end
        success(activated)
      rescue Refused
        invalid
      rescue AuditLoggable::AuditWriteFailed
        failure(:activation_failed)
      end

      private

      # [invitation, user] when every rule holds right now (no lock), else nil.
      def usable(token, now)
        invitation = AccountInvitation.find_by_token(token)
        return nil if invitation.nil?

        user = User.includes(:business).find_by(id: invitation.user_id, business_id: invitation.business_id)
        user && eligible?(invitation, user, now) ? [ invitation, user ] : nil
      end

      def eligible?(invitation, user, now)
        invitation.usable?(now) && user.business_id == invitation.business_id && user.business&.active? &&
          user.active_for_authentication? && user.pending_activation? && invitation.contact_snapshot_matches?(user)
      end

      # Locks the account, then the invitation (the order every account write
      # uses), re-checks every rule, runs the method's own check, marks the
      # stored email verified and binds a fresh grant to the invitation.
      def locked_verification(invitation_id, now)
        grant = nil
        User.transaction do
          invitation = AccountInvitation.find(invitation_id)
          user = User.lock.find_by(id: invitation.user_id, business_id: invitation.business_id)
          locked = AccountInvitation.lock.find(invitation_id)
          refuse! unless user && eligible?(locked, user, now) && user.email.present?

          method = yield(locked, user)
          ContactTrust.mark_verified!(user, "email", at: now) unless user.contact_verified?("email")
          grant = issue_grant!(locked, user, method, now)
        end
        success(grant)
      rescue Refused
        invalid
      end

      def issue_grant!(invitation, user, method, now)
        secret = SecureRandom.urlsafe_base64(32)
        expires_at = now + GRANT_LIFETIME
        invitation.update_columns(contact_verified_at: now, verification_method: method,
                                  grant_digest: AccountInvitation.digest(:grant, grant_input(invitation, user, secret)),
                                  grant_expires_at: expires_at, updated_at: now)
        Grant.new(token: secret, expires_at: expires_at, verification_method: method)
      end

      # The grant is only valid for this invitation, account, business and purpose.
      def grant_input(invitation, user, secret) = [ GRANT_PURPOSE, invitation.id, user.id, user.business_id, secret ].join(":")

      def grant_matches?(invitation, user, secret, now)
        return false if invitation.grant_digest.blank? || invitation.grant_expires_at.nil? || invitation.grant_expires_at <= now

        ActiveSupport::SecurityUtils.secure_compare(invitation.grant_digest,
                                                    AccountInvitation.digest(:grant, grant_input(invitation, user, secret.to_s)))
      end

      def bound_challenge?(invitation, public_id) = challenge_matches?(invitation, public_id)

      # Only the challenge started for this invitation (its public id, digested).
      def challenge_matches?(invitation, public_id)
        return false if invitation.email_challenge_digest.blank? || public_id.blank?

        ActiveSupport::SecurityUtils.secure_compare(invitation.email_challenge_digest,
                                                    AccountInvitation.digest(:challenge, public_id.to_s))
      end

      # Google's verified, authoritative email equals the stored email exactly,
      # exactly one account uses it, and the Google account is not linked to
      # another account.
      def google_matches?(claims, user)
        stored = Destination.email(user.email)
        return false if stored.nil? || claims.email_verified != true || !Google.authoritative_email?(claims)
        return false unless Destination.email(claims.email) == stored
        return false unless SignInEligibility.account_for_email(stored)&.id == user.id

        !ExternalIdentity.live.where(provider: Google::PROVIDER, subject: claims.subject).where.not(user_id: user.id).exists?
      rescue SignInEligibility::AmbiguousEmail
        false
      end

      def methods_for(user)
        { email_code: email_code_available?(user), google: google_available?(user) }
      end

      def email_code_available?(user)
        user.email.present? && SignInMethods.email_otp_enabled? && Messaging.available?("email")
      end

      def google_available?(user) = user.email.present? && Google.enabled?

      def google_verifier = @google_verifier ||= Google::IdTokenVerifier.new

      def email_hint(email)
        return nil if email.blank?

        local, domain = email.to_s.split("@", 2)
        "#{local.to_s[0]}•••@#{domain}"
      end

      def phone_hint(phone)
        digits = phone.to_s.gsub(/\D/, "")
        digits.length >= 2 ? "••••••#{digits[-2..]}" : nil
      end

      def refuse! = raise(Refused)
      def wrap(result) = Result.new(ok: result.ok?, record: result.record, error: result.error, retry_after: result.retry_after)
      def success(record) = Result.new(ok: true, record: record)
      def failure(error) = Result.new(ok: false, error: error)
      def invalid = failure(:invalid)
    end
  end
end
