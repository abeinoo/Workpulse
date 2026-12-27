# Business discovery + self-service join requests (2026-12-25).
#
# registration_requests gains `source`:
#   link      — submitted through a business's registration link (OTP D3; unchanged);
#   directory — submitted after the applicant found the business in the public
#               business directory and filled in their own employee data.
# A directory request has no link, so registration_link_id becomes nullable;
# a check keeps every link request bound to its link.
#
# registration_request_profiles — the applicant's employee data and ID photos
# (Active Storage, attached to this row), one per directory request. The same
# columns as employee_data_request_revisions (EmployeeProfileFields). Columns
# are nullable only so the 12-month PII redaction (D15) can clear them; the
# model requires the employee fields when a profile is created.
#
# Additive: existing rows default to source 'link' and keep their link.
class AddDirectoryJoinRequests < ActiveRecord::Migration[8.1]
  def change
    add_column :registration_requests, :source, :string, null: false, default: "link"
    change_column_null :registration_requests, :registration_link_id, true
    add_check_constraint :registration_requests, "source IN ('link', 'directory')",
                         name: "registration_requests_source_check"
    add_check_constraint :registration_requests, "source <> 'link' OR registration_link_id IS NOT NULL",
                         name: "registration_requests_link_source_has_link"

    create_table :registration_request_profiles do |t|
      t.references :registration_request, null: false, foreign_key: true, index: { unique: true }
      t.string :full_name
      t.string :national_id
      t.date   :identity_card_expiry_date
      t.date   :date_of_birth
      t.string :phone_number
      t.text   :address
      t.string :job_title
      t.date   :hire_date
      t.string :emergency_contact_name
      t.string :emergency_contact_phone
      t.string :emergency_contact_relationship
      t.text   :applicant_notes
      t.datetime :redacted_at
      t.datetime :created_at, null: false
    end
  end
end
