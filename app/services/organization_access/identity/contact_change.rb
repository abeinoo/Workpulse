module OrganizationAccess
  module Identity
    # Self-service change of a login contact (OTP §9.4, §10.2; D12, D16, Q-F2).
    #
    #   start   — current password + new value → a one-time code to the NEW
    #             value (the old value keeps working until confirmation). A wrong
    #             password, an unchanged value and a value already used by any
    #             account all get the SAME generic refusal (Q-F2: no existence
    #             signal), rate-limited per user by the caller.
    #   confirm — one transaction: lock the user, consume the proof (its
    #             encrypted destination is the new value), re-check it is still
    #             free, store it as verified, save (the User hook cancels every
    #             other open challenge; grants die with the contact change),
    #             audit with masked hints — then, after commit, notify the OLD
    #             contact (D12).
    # Administrator edits go through OrganizationAccess::Accounts and stay
    # unverified (User invariant).
    class ContactChange
      include AuditLoggable

      PURPOSE = "contact_change".freeze
      NOTICE_TEMPLATE = "contact_changed_notice".freeze

      Result = Struct.new(:ok, :record, :error, :retry_after, keyword_init: true) { def ok? = ok }

      def start(user:, kind:, new_value:, current_password:, channel:, locale: I18n.locale)
        kind = kind.to_s
        return failure(:unavailable) unless Flags.enabled?(:contact_change, business: user.business)
        return failure(:invalid_kind) unless User::CONTACT_KINDS.include?(kind)

        destination = Destination.canonical(new_value, business: user.business)
        return failure(:invalid_destination) if destination.nil? || kind_of(destination) != kind
        return failure(:invalid_channel) unless channel.blank? || Destination.channels_for_kind(Destination.kind_of(destination)).include?(channel.to_s)
        return failure(:change_refused) unless user.valid_password?(current_password.to_s)
        return failure(:change_refused) if unchanged?(user, kind, destination) || taken?(destination, except: user)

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
        notice = nil
        User.transaction do
          locked = User.lock.find(user.id)
          new_value = Verification.consume!(proof, purpose: PURPOSE)
          raise Verification::NotConsumable, "not this account" unless proof.subject_type == "User" && proof.subject_id == locked.id
          raise Verification::NotConsumable, "account inactive" unless locked.active?

          kind = kind_of(new_value)
          raise Verification::NotConsumable, "value taken" if taken?(new_value, except: locked)

          old_value = locked.public_send(kind)
          OrganizationAccess::Accounts.stage(actor: locked, user: locked, attributes: { kind => new_value })
          locked.assign_verified_contact(kind, new_value)
          locked.save!
          log_audit!(actor: locked, auditable: locked, action: "contact_changed",
                     metadata: { kind: kind, old_hint: mask(old_value), new_hint: mask(new_value), challenge: proof.public_id })
          notice = [ locked, kind, old_value ] if old_value.present?
        end
        notify_old_contact(*notice) if notice
        Result.new(ok: true, record: kind_of_value(proof))
      rescue Verification::NotConsumable, ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
        failure(:change_refused)
      end

      private

      def kind_of(destination) = Destination.kind_of(destination) == :email ? "email" : "phone_number"

      def kind_of_value(proof) = Verification.kind_of(proof.channel) == :email ? "email" : "phone_number"

      def owned?(user, public_id)
        public_id.present? && Verification.issued_to?(public_id: public_id, purpose: PURPOSE, subject: user)
      end

      def unchanged?(user, kind, destination)
        current = user.public_send(kind)
        current.present? && Destination.canonical(current, business: user.business) == destination
      end

      # Global (D-1) uniqueness, phone numbers in every equivalent stored form.
      def taken?(destination, except:)
        if destination.include?("@")
          User.where.not(id: except.id).where("LOWER(email) = ?", destination.downcase).exists?
        else
          User.where.not(id: except.id).where(phone_number: PhoneNumber.stored_forms(destination) + [ destination ]).exists?
        end
      end

      def notify_old_contact(user, kind, old_value)
        destination = Destination.canonical(old_value, business: user.business)
        return if destination.nil?

        channel = kind == "email" ? "email" : Flags.channels_for(:phone).first
        return if channel.nil?

        Messaging.deliver(channel: channel, destination: destination, template: NOTICE_TEMPLATE, category: "notice",
                          business_id: user.business_id,
                          locale: user.preferred_locale.presence || user.business.default_locale.presence || I18n.default_locale,
                          variables: { kind: I18n.t("profile.contacts.labels.#{kind}",
                                                    locale: user.preferred_locale.presence || I18n.default_locale) })
      rescue StandardError => e
        Rails.error.report(e.class.new("contact change notice failed"), handled: true, context: { user_id: user.id })
      end

      def mask(value)
        return nil if value.blank?

        value.include?("@") ? "#{value[0]}•••@#{value.split('@', 2).last}" : "••••••#{value.gsub(/\D/, '')[-2..]}"
      end

      def wrap(result) = Result.new(ok: result.ok?, record: result.record, error: result.error, retry_after: result.retry_after)
      def failure(error) = Result.new(ok: false, error: error)
    end
  end
end
