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
    # national ID now belongs to another employee). The applicant never enters
    # a hire date: the reviewer gives it with the approval (required for a
    # directory request, after the date of birth) and it is audited.
    #
    # Reject: a note is required; no message is sent (TQ-8).
    class RegistrationReview
      include AuditLoggable

      APPROVED_TEMPLATE = "registration_approved".freeze

      Result = Struct.new(:ok, :record, :error, keyword_init: true) { def ok? = ok }

      # hire_date: the reviewer's, required for a directory request (whose
      # applicant never enters one); ignored for a link request, unchanged.
      def approve(actor:, request_id:, hire_date: nil)
        user = nil
        request = nil
        refused = false
        hire_error = nil
        RegistrationRequest.transaction do
          request = RegistrationRequest.where(business_id: actor.business_id).lock.find(request_id)
          raise ActiveRecord::Rollback unless request.open?

          hired_on = nil
          if request.profile
            hired_on, hire_error = reviewed_hire_date(hire_date, request.profile)
            next if hire_error
          end

          if identifier_taken?(request)
            refused = true
            log_audit!(actor: actor, auditable: request, action: "registration_approval_refused",
                       metadata: { reason: "identifier_unavailable", kind: request.contact_kind })
            next
          end

          kind = request.contact_kind
          user = build_account(request, kind, hired_on)
          user.save!
          # Only a contact a one-time code proved is marked verified; an
          # unverified directory request's contacts stay unverified until the
          # employee's own activation proves them.
          ContactTrust.mark_verified!(user, kind, at: request.contact_verified_at) if request.contact_verified?
          request.update!(status: "approved", reviewed_by: actor, reviewed_at: Time.current, user: user)
          log_audit!(actor: actor, auditable: request, action: "registration_approved",
                     metadata: { user_id: user.id, kind: kind, channel: request.verified_channel,
                                 contact_verified: request.contact_verified?,
                                 source: request.source, employee_data: request.profile.present?,
                                 hire_date: hired_on&.iso8601 }.compact)
        end

        return failure(hire_error) if hire_error
        return failure(:identifier_unavailable) if refused
        return failure(:not_open) if user.nil?

        notify_approved(request, user)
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
      # The reviewer's hire date: a real date, after the applicant's date of
      # birth (the employee form's rule). Returns [date, nil] or [nil, error].
      def reviewed_hire_date(value, profile)
        return [ nil, :hire_date_required ] if value.blank?

        date = value.is_a?(Date) ? value : Date.iso8601(value.to_s)
        return [ nil, :hire_date_invalid ] if date.year < 1900 || date.year > 9999
        return [ nil, :hire_date_before_birth ] if profile.date_of_birth && date <= profile.date_of_birth

        [ date, nil ]
      rescue Date::Error
        [ nil, :hire_date_invalid ]
      end

      def build_account(request, kind, hire_date = nil)
        profile = request.profile
        login = { kind => request.contact }
        login["phone_number"] = profile.phone_number if profile && kind == "email" && profile.phone_number.present?
        login["email"] = profile.email if profile && kind == "phone_number" && profile.email.present?
        user = OrganizationAccess::Accounts.build(business_id: request.business_id, login: login)
        if profile
          OrganizationAccess::RegistrationProfile.assign_employee_data!(user, profile: profile, hire_date: hire_date)
        else
          OrganizationAccess::RegistrationProfile.assign!(user, first_name: request.first_name, last_name: request.last_name)
        end
        user
      end

      def identifier_taken?(request)
        return true if applicant_email_taken?(request)

        if request.email.present?
          User.where("LOWER(email) = ?", request.email.downcase).exists?
        else
          User.where(phone_number: PhoneNumber.stored_forms(request.phone_number) + [ request.phone_number ]).to_a
              .any? { |u| PhoneNumber.equivalent?(u.phone_number, request.phone_number) || u.phone_number == request.phone_number }
        end
      end

      # The applicant's optional email (a second login on approval) is one more
      # identifier that must still be free.
      def applicant_email_taken?(request)
        email = request.profile&.email
        email.present? && request.contact_kind == "phone_number" && User.where("LOWER(email) = ?", email.downcase).exists?
      end

      # A verified request is answered on the channel that verified it; an
      # unverified one on a live channel for the applicant's own contact (the
      # email when there is one, else the phone). The notice carries no link:
      # the new account is activated through an administrator's invitation
      # (account invitations, 2026-12-27), never by a link in this message.
      def notice_route(request, user)
        return [ request.verified_channel, request.contact ] if request.contact_verified?
        return [ "email", user.email ] if user.email.present? && Messaging.live?("email")

        channel = Destination.channels_for_kind(:phone).find { |name| Messaging.live?(name) }
        channel && [ channel, request.phone_number ]
      end

      def notify_approved(request, user)
        channel, destination = notice_route(request, user)
        return if channel.nil?

        Messaging.deliver(channel: channel, destination: destination, template: APPROVED_TEMPLATE,
                          category: "notice", business_id: request.business_id,
                          locale: user.business.default_locale.presence || I18n.default_locale,
                          variables: { business: user.business.name })
      rescue StandardError => e
        Rails.error.report(e.class.new("registration approval notice failed"), handled: true,
                                                                                context: { registration_request_id: request.id })
      end

      def failure(error) = Result.new(ok: false, error: error)
    end
  end
end
