# One self-registration submission awaiting administrator review (OTP P6; D4 —
# a distinct aggregate from EmployeeDataRequest; TQ-2 states). Created only by
# OrganizationAccess::Identity::RegistrationSubmission; decided only by
# RegistrationReview.
#
# A link request is always created after a one-time code proved its contact.
# A directory request is created WITHOUT one while directory contact
# verification is off (temporary, 2026-12-25): verified_channel and
# contact_verified_at then stay NULL (#contact_verified? false) — the database
# enforces that a link request is always verified.
#
# source:
#   link      — through the business's registration link (names only);
#   directory — the applicant found the business in the public directory and
#               submitted their own employee data and ID photos (profile).
class RegistrationRequest < ApplicationRecord
  STATUSES = %w[pending_review approved rejected expired].freeze
  SOURCES  = %w[link directory].freeze
  OPEN_TTL = 30.days    # D14: pending requests expire after 30 days
  REAPPLY_AFTER = 7.days # D14: a rejected applicant may reapply after 7 days
  RETENTION = 12.months  # D15

  belongs_to :business
  belongs_to :registration_link, class_name: "BusinessRegistrationLink", inverse_of: :registration_requests,
                                 optional: true
  belongs_to :reviewed_by, class_name: "User", optional: true
  belongs_to :user, optional: true
  has_one    :profile, class_name: "RegistrationRequestProfile", inverse_of: :registration_request,
                       dependent: :restrict_with_exception

  validates :status, inclusion: { in: STATUSES }
  validates :source, inclusion: { in: SOURCES }
  validates :registration_link, presence: true, if: :link?

  scope :pending_review, -> { where(status: "pending_review") }

  def pending_review? = status == "pending_review"
  def link?      = source == "link"
  def directory? = source == "directory"
  def open?(now = Time.current) = pending_review? && expires_at > now

  def contact_verified? = contact_verified_at.present?
  def contact = phone_number.presence || email
  def contact_kind = phone_number.present? ? "phone_number" : "email"
  def full_name = "#{first_name} #{last_name}".strip
end
