# The employee basic-data fields shared by every intake that becomes an
# employee record:
#
#   * EmployeeDataRequestRevision — a manager's Employee Add Request;
#   * RegistrationRequestProfile  — an applicant's own self-service join request.
#
# One field list, one set of normalization and validation rules, and the same
# check against the employee (User) model's own rules (#valid_as_employee), so
# no intake can be weaker than the employee form. EmployeeDataRequests::
# EmployeeAttributes maps these fields onto a User.
#
# This concern names no domain: each including model supplies, from its own
# side of the module boundary,
#   #profile_today        — "today" for the date rules (the business day);
#   #employee_rule_errors — the employee model's errors for this data, as
#                           [field, type, options] (empty while the business
#                           is unknown). Workforce computes them with
#                           EmployeeDataRequests::EmployeeAttributes.employee_rule_errors;
#                           Organization & Access reaches it through
#                           OrganizationAccess::RegistrationProfile.
module EmployeeProfileFields
  extend ActiveSupport::Concern

  # Address is optional (as on the employee record). The emergency phone, hire
  # date and ID expiry are required so every approved employee has them.
  REQUIRED_FIELDS = %i[
    full_name national_id phone_number date_of_birth
    identity_card_expiry_date hire_date emergency_contact_phone
  ].freeze
  # In form order. Each maps 1:1 onto an existing users column.
  DATA_FIELDS = %i[
    full_name national_id identity_card_expiry_date date_of_birth
    phone_number address
    job_title hire_date
    emergency_contact_name emergency_contact_phone emergency_contact_relationship
  ].freeze
  DATE_FIELDS = %i[date_of_birth identity_card_expiry_date hire_date].freeze
  LTR_FIELDS  = %i[national_id phone_number emergency_contact_phone].freeze
  # Form / review-page grouping.
  FIELD_GROUPS = {
    personal:  %i[full_name date_of_birth phone_number address],
    identity:  %i[national_id identity_card_expiry_date],
    job:       %i[job_title hire_date],
    emergency: %i[emergency_contact_name emergency_contact_phone emergency_contact_relationship]
  }.freeze

  # Arabic-Indic (٠-٩) and Extended Arabic-Indic / Persian (۰-۹) digits → ASCII,
  # so a number typed on an Arabic phone keyboard validates and matches.
  ARABIC_DIGITS = "٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹".freeze
  ASCII_DIGITS  = "01234567890123456789".freeze

  class_methods do
    def normalize_digits(value)
      value.to_s.tr(ARABIC_DIGITS, ASCII_DIGITS)
    end

    def normalize_phone(value)
      return nil if value.blank?

      ascii  = normalize_digits(value).strip
      digits = ascii.gsub(/\D/, "")
      ascii.start_with?("+") ? "+#{digits}" : digits
    end
  end

  included do
    include Attachable

    has_one_attached :id_front
    has_one_attached :id_back

    validates_attachment :id_front,
      content_types: Attachable::IMAGE_CONTENT_TYPES,
      max_size:      Attachable::DEFAULT_DOCUMENT_SIZE
    validates_attachment :id_back,
      content_types: Attachable::IMAGE_CONTENT_TYPES,
      max_size:      Attachable::DEFAULT_DOCUMENT_SIZE

    normalizes :full_name,    with: ->(v) { v.to_s.squish }
    normalizes :national_id,  with: ->(v) { normalize_digits(v).gsub(/\s|-/, "") }
    normalizes :phone_number, :emergency_contact_phone, with: ->(v) { normalize_phone(v) }
    normalizes :address,       with: ->(v) { v.to_s.strip.presence }
    normalizes :job_title, :emergency_contact_name, :emergency_contact_relationship,
               with: ->(v) { v.to_s.squish.presence }

    validates(*(REQUIRED_FIELDS - %i[hire_date]), presence: true)
    # Required wherever the intake itself carries the hire date; a self-service
    # applicant doesn't (RegistrationRequestProfile: the reviewer sets it at approval).
    validates :hire_date, presence: true, if: :hire_date_required?
    # Egyptian national ID: exactly 14 digits (stricter than, and on top of, the
    # employee form's own rules — see #valid_as_employee).
    validates :national_id, format: { with: /\A\d{14}\z/, message: :invalid_national_id }, allow_blank: true
    validates :phone_number, :emergency_contact_phone, format: { with: /\A\+?\d{8,15}\z/ }, allow_blank: true
    validates :full_name, length: { maximum: 150 }
    validates :address,   length: { maximum: 500 }
    validates :job_title, :emergency_contact_name, :emergency_contact_relationship, length: { maximum: 100 }
    validate  :full_name_has_two_parts
    validate  :dates_plausible
    validate  :id_front_attached
    validate  :id_back_attached
    validate  :valid_as_employee
  end

  # The employee record splits the name: first word → first_name, the rest →
  # last_name (full_name reassembles it unchanged).
  def name_parts
    first, rest = full_name.to_s.split(" ", 2)
    [ first, rest.to_s ]
  end

  # Data-field values, for pre-filling a resubmission / correction.
  def data_attributes
    DATA_FIELDS.index_with { |f| public_send(f) }
  end

  # Data fields whose value differs from `other`.
  def changed_data_fields_since(other)
    return [] unless other

    DATA_FIELDS.reject { |f| public_send(f) == other.public_send(f) }
  end

  private

  # Overridden by an intake whose hire date is set elsewhere.
  def hire_date_required? = true

  def profile_today
    raise NotImplementedError, "#{self.class} must define #profile_today"
  end

  def employee_rule_errors
    raise NotImplementedError, "#{self.class} must define #employee_rule_errors"
  end

  def full_name_has_two_parts
    return if full_name.blank?

    errors.add(:full_name, :needs_two_parts) if full_name.split.size < 2
  end

  def dates_plausible
    if date_of_birth
      errors.add(:date_of_birth, :in_future) if date_of_birth > profile_today
      errors.add(:date_of_birth, :too_old)   if date_of_birth < Date.new(1900, 1, 1)
    end
    return unless date_of_birth

    errors.add(:hire_date, :before_birth) if hire_date && hire_date <= date_of_birth
    errors.add(:identity_card_expiry_date, :before_birth) if identity_card_expiry_date && identity_card_expiry_date <= date_of_birth
  end

  def id_front_attached
    errors.add(:id_front, :blank) unless id_front.attached?
  end

  def id_back_attached
    errors.add(:id_back, :blank) unless id_back.attached?
  end

  # The employee (User) model's own validations on the employee this record
  # would create — uniqueness of phone / national ID, lengths, date of birth —
  # so the intake enforces exactly what the employee form enforces. Fields
  # that already failed an intake-level rule aren't reported twice.
  def valid_as_employee
    already_invalid = errors.attribute_names.to_set
    employee_rule_errors.each do |field, type, options|
      next if already_invalid.include?(field) || errors.added?(field, type, **options)

      errors.add(field, type, **options)
    end
  end
end
