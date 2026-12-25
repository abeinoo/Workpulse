module OrganizationAccess
  module Identity
    # Administrator decision on a self-registration request (OTP §9.5; D4, D7,
    # TQ-2, TQ-3, TQ-8, Q-F2). Authorization (RegistrationRequestPolicy) is the
    # controller's; this service loads the request inside the actor's business.
    #
    # Approve: lock the request; re-check that the verified identifier is still
    # free across ALL businesses (D-1 global uniqueness). If not, refuse with the
    # limited signal "identifier unavailable" only — never which business or
    # account holds it (Q-F2) — and audit the refusal with masked metadata.
    # Otherwise build the account through OrganizationAccess::Accounts, set the
    # names through the Workforce contract, mark the contact verified, audit, and
    # after commit send the applicant the activation link (TQ-8).
    # A directory request carries the applicant's own employee data and ID
    # photos (RegistrationRequestProfile): the account is then built from it
    # through the same contract (RegistrationProfile.assign_employee_data!),
    # with the verified contact as login, and refused with the employee
    # model's own messages when that data no longer passes them (e.g. the
    # national ID now belongs to another employee).
    #
    # Reject: a note is required; no message is sent (TQ-8).
    class RegistrationReview
      include AuditLoggable

      APPROVED_TEMPLATE = "registration_approved".freeze

      Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

      def approve(actor:, request_id:, activation_url:)
        user = nil
        request = nil
        refused = false
        RegistrationRequest.transaction do
          request = RegistrationRequest.where(business_id: actor.business_id).lock.find(request_id)
          raise ActiveRecord::Rollback unless request.open?

          if identifier_taken?(request)
            refused = true
            log_audit!(actor: actor, auditable: request, action: "registration_approval_refused",
                       metadata: { reason: "identifier_unavailable", kind: request.contact_kind })
            next
          end

          kind = request.contact_kind
          user = build_account(request, kind)
          user.save!
          ContactTrust.mark_verified!(user, kind, at: request.contact_verified_at)
          request.update!(status: "approved", reviewed_by: actor, reviewed_at: Time.current, user: user)
          log_audit!(actor: actor, auditable: request, action: "registration_approved",
                     metadata: { user_id: user.id, kind: kind, channel: request.verified_channel,
                                 source: request.source, employee_data: request.profile.present? })
        end

        return failure(:identifier_unavailable) if refused
        return failure(:not_open) if user.nil?

        notify_approved(request, user, activation_url)
        Result.new(ok: true, record: user)
      rescue ActiveRecord::RecordNotUnique
        failure(:identifier_unavailable)
      rescue ActiveRecord::RecordInvalid => e
        Result.new(ok: false, error: :invalid, record: e.record.is_a?(User) ? e.record.errors.full_messages : nil)
      end

      def reject(actor:, request_id:, note:)
        return failure(:note_required) if note.to_s.strip.blank?

        rejected = false
        RegistrationRequest.transaction do
          request = RegistrationRequest.where(business_id: actor.business_id).lock.find(request_id)
          next unless request.open?

          request.update!(status: "rejected", reviewed_by: actor, reviewed_at: Time.current, decision_note: note.to_s.strip)
          log_audit!(actor: actor, auditable: request, action: "registration_rejected")
          rejected = true
        end
        rejected ? Result.new(ok: true) : failure(:not_open)
      end

      # Q-F2: the only cross-business information a reviewer ever receives.
      def self.identifier_available?(request) = !new.send(:identifier_taken?, request)

      private

      # The verified contact is the login. A directory applicant's phone,
      # when the code went to their email, is added as a second (unverified)
      # login — exactly as an Employee Add Request's phone becomes one.
      def build_account(request, kind)
        profile = request.profile
        login = { kind => request.contact }
        login["phone_number"] = profile.phone_number if profile && kind == "email" && profile.phone_number.present?
        user = OrganizationAccess::Accounts.build(business_id: request.business_id, login: login)
        if profile
          OrganizationAccess::RegistrationProfile.assign_employee_data!(user, profile: profile)
        else
          OrganizationAccess::RegistrationProfile.assign!(user, first_name: request.first_name, last_name: request.last_name)
        end
        user
      end

      def identifier_taken?(request)
        if request.email.present?
          User.where("LOWER(email) = ?", request.email.downcase).exists?
        else
          User.where(phone_number: PhoneNumber.stored_forms(request.phone_number) + [ request.phone_number ]).to_a
              .any? { |u| PhoneNumber.equivalent?(u.phone_number, request.phone_number) || u.phone_number == request.phone_number }
        end
      end

      def notify_approved(request, user, activation_url)
        Messaging.deliver(channel: request.verified_channel, destination: request.contact, template: APPROVED_TEMPLATE,
                          category: "notice", business_id: request.business_id,
                          locale: user.business.default_locale.presence || I18n.default_locale,
                          variables: { business: user.business.name, url: activation_url })
      rescue StandardError => e
        Rails.error.report(e.class.new("registration approval notice failed"), handled: true,
                                                                                context: { registration_request_id: request.id })
      end

      def failure(error) = Result.new(ok: false, error: error)
    end
  end
end
