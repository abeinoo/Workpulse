# One verified self-registration submission awaiting administrator review
# (OTP P6; D4 — a distinct aggregate from EmployeeDataRequest; TQ-2 states).
# Created only by OrganizationAccess::Identity::RegistrationSubmission after a
# one-time code proved the contact; decided only by RegistrationReview.
class RegistrationRequest < ApplicationRecord
  STATUSES = %w[pending_review approved rejected expired].freeze
  OPEN_TTL = 30.days    # D14: pending requests expire after 30 days
  REAPPLY_AFTER = 7.days # D14: a rejected applicant may reapply after 7 days
  RETENTION = 12.months  # D15

  belongs_to :business
  belongs_to :registration_link, class_name: "BusinessRegistrationLink", inverse_of: :registration_requests
  belongs_to :reviewed_by, class_name: "User", optional: true
  belongs_to :user, optional: true

  validates :status, inclusion: { in: STATUSES }

  scope :pending_review, -> { where(status: "pending_review") }

  def pending_review? = status == "pending_review"
  def open?(now = Time.current) = pending_review? && expires_at > now

  def contact = phone_number.presence || email
  def contact_kind = phone_number.present? ? "phone_number" : "email"
  def full_name = "#{first_name} #{last_name}".strip
end
