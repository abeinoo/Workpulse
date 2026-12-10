module OrganizationAccess
  # Daily self-registration housekeeping (config/recurring.yml):
  #   * D14 — pending requests past their 30-day expiry become expired;
  #   * D15 — decided / expired requests older than 12 months lose their PII
  #     (names, contacts, contact digest, IP digest, decision note); the row,
  #     its status and timestamps remain for counts and the audit trail.
  class RegistrationHousekeepingJob < ApplicationJob
    queue_as :background

    def perform
      now = Time.current
      RegistrationRequest.pending_review.where(expires_at: ..now).update_all(status: "expired", updated_at: now)
      RegistrationRequest.where(status: %w[approved rejected expired], redacted_at: nil)
                         .where(updated_at: ...RegistrationRequest::RETENTION.ago)
                         .update_all(first_name: nil, last_name: nil, phone_number: nil, email: nil,
                                     contact_digest: nil, submitted_ip_digest: nil, decision_note: nil,
                                     redacted_at: now, updated_at: now)
    end
  end
end
