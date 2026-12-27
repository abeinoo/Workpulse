# The employee data and ID photos an applicant submitted with a self-service
# join request (source "directory"). One per request, written once by
# OrganizationAccess::Identity::RegistrationSubmission inside the transaction
# that creates the request, and immutable afterwards — the only later change
# is the 12-month PII redaction (D15, RegistrationHousekeepingJob), which
# clears the columns with update_all and purges the photos.
#
# Fields, normalization and validation are the Employee Add Request's
# (EmployeeProfileFields), so a self-service applicant is held to exactly the
# employee form's rules — with one difference: the employee model's
# uniqueness errors are not reported to the anonymous applicant (OTP D7);
# the reviewer meets them at approval.
#
# The ID photos are served only through the authorized reviewer action
# (Admin::RegistrationRequestsController#document; RegistrationRequestPolicy#document?).
class RegistrationRequestProfile < ApplicationRecord
  include EmployeeProfileFields

  class ImmutableProfileError < StandardError; end

  # What the applicant may submit. Left out, both set by the business:
  #   job_title — the job title catalog is internal configuration, set by an
  #               administrator after approval;
  #   hire_date — entered by the reviewer at approval
  #               (OrganizationAccess::Identity::RegistrationReview#approve).
  # The hire_date column stays (always NULL for an applicant) so the shared
  # field set needs no migration.
  APPLICANT_FIELDS = (DATA_FIELDS - %i[job_title hire_date]).freeze
  # email: the applicant's own, optional — application data only. It is never
  # verified here; it becomes an (unverified) second login only when an
  # administrator approves the request.
  PERMITTED = (APPLICANT_FIELDS + %i[email applicant_notes id_front id_back]).freeze

  # Validated before its request exists (the form is checked before the code
  # is spent); the NOT NULL foreign key still requires it on save.
  belongs_to :registration_request, inverse_of: :profile, optional: true

  # The applicant fills this in for an employer that hasn't seen it yet, so the
  # business is set explicitly before the request row exists.
  attr_writer :business

  # Labels and messages: config/locales/registration_profile.*.yml (the
  # Employee Add Request's, for the same fields).
  normalizes :applicant_notes, with: ->(v) { v.to_s.strip.presence }
  normalizes :email, with: ->(v) { v.to_s.strip.downcase.presence }
  validates :applicant_notes, length: { maximum: 2000 }
  validates :email, format: { with: URI::MailTo::EMAIL_REGEXP }, length: { maximum: 255 }, allow_blank: true
  validates :job_title, :hire_date, absence: true, on: :create

  before_update  { raise ImmutableProfileError, "registration request profiles are immutable" }
  before_destroy(prepend: true) { raise ImmutableProfileError, "registration request profiles are immutable" }

  def redacted? = redacted_at.present?

  private

  def business = @business || registration_request&.business

  def hire_date_required? = false

  def profile_today
    business ? BusinessDay.current(context: business) : Date.current
  end

  # Without the employee model's uniqueness errors: an anonymous applicant
  # must never learn whether an account exists (OTP D7).
  def employee_rule_errors
    return [] unless business

    OrganizationAccess::RegistrationProfile.employee_rule_errors(self, business_id: business.id)
  end
end
