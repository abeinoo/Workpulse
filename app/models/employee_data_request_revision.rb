# One version of an EmployeeDataRequest's employee data + ID photos: either a
# manager's submission or a reviewer's correction (source). Immutable once
# created — a resubmission or correction appends a new revision, so every value
# ever submitted, and every change a reviewer made, stays in the history.
class EmployeeDataRequestRevision < ApplicationRecord
  include EmployeeProfileFields

  class ImmutableRevisionError < StandardError; end

  SOURCES = %w[submission reviewer_correction].freeze

  # Employee basic-data fields, their normalization and validation:
  # EmployeeProfileFields (shared with the self-service join request profile).

  belongs_to :employee_data_request, inverse_of: :revisions
  belongs_to :submitted_by, class_name: "User"

  normalizes :manager_notes, with: ->(v) { v.to_s.strip.presence }

  validates :source, inclusion: { in: SOURCES }
  validates :revision_number, presence: true, numericality: { only_integer: true, greater_than: 0 }
  validates :manager_notes, length: { maximum: 2000 }

  before_update  { raise ImmutableRevisionError, "employee data request revisions are immutable" }
  before_destroy(prepend: true) { raise ImmutableRevisionError, "employee data request revisions are immutable" }

  def submission?          = source == "submission"
  def reviewer_correction? = source == "reviewer_correction"

  # Everything that differs from `other` (the previous revision): data fields,
  # notes, and ID photos when a new file was uploaded. Drives the history diff.
  def changed_fields_since(other)
    return [] unless other

    fields = changed_data_fields_since(other)
    fields << :manager_notes if manager_notes != other.manager_notes
    fields << :id_front if id_front.blob&.id != other.id_front.blob&.id
    fields << :id_back  if id_back.blob&.id  != other.id_back.blob&.id
    fields
  end

  private

  def business = employee_data_request&.business

  def profile_today
    business ? BusinessDay.current(context: business) : Date.current
  end

  def employee_rule_errors
    return [] unless business

    EmployeeDataRequests::EmployeeAttributes.employee_rule_errors(self, business_id: business.id)
  end
end
