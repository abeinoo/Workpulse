module OrganizationAccess
  # Daily self-registration housekeeping (config/recurring.yml):
  #   * D14 — pending requests past their 30-day expiry become expired;
  #   * D15 — decided / expired requests older than 12 months lose their PII
  #     (names, contacts, contact digest, IP digest, decision note) and, for a
  #     directory request, its profile's employee data and ID photos; the rows,
  #     the status and timestamps remain for counts and the audit trail.
  class RegistrationHousekeepingJob < ApplicationJob
    queue_as :background

    def perform
      now = Time.current
      RegistrationRequest.pending_review.where(expires_at: ..now).update_all(status: "expired", updated_at: now)
      due = RegistrationRequest.where(status: %w[approved rejected expired], redacted_at: nil)
                               .where(updated_at: ...RegistrationRequest::RETENTION.ago)
      redact_profiles(due, now)
      due.update_all(first_name: nil, last_name: nil, phone_number: nil, email: nil,
                                     contact_digest: nil, submitted_ip_digest: nil, decision_note: nil,
                                     redacted_at: now, updated_at: now)
    end

    private

    def redact_profiles(requests, now)
      profiles = RegistrationRequestProfile.where(registration_request_id: requests.select(:id), redacted_at: nil)
      profiles.includes(:id_front_attachment, :id_back_attachment).find_each do |profile|
        profile.id_front.purge
        profile.id_back.purge
      end
      profiles.update_all(
        full_name: nil, national_id: nil, identity_card_expiry_date: nil, date_of_birth: nil, phone_number: nil,
        address: nil, job_title: nil, hire_date: nil, emergency_contact_name: nil, emergency_contact_phone: nil,
        emergency_contact_relationship: nil, applicant_notes: nil, email: nil, redacted_at: now
      )
    end
  end
end
