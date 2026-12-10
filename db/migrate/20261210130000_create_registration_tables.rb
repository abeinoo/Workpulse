# Self-registration with administrator approval (OTP P6; D3, D4, D7, D14, D15,
# TQ-2; docs/architecture/otp_verification_architecture.md §5.6–5.7, §9.5).
#
# business_registration_links — one active, rotatable, revocable link per
#   business (branch links reserved, D3). token_digest (SHA-256) for lookup;
#   token Active-Record-encrypted so authorized admins can show the link / QR.
# registration_requests — one row per verified anonymous submission; a
#   distinct aggregate from employee_data_requests (D4). The verified contact
#   is stored canonically; contact_digest drives the one-open-request and
#   7-day reapply rules; names / contacts / IP digest are redacted after 12
#   months (D15).
#
# Additive only.
class CreateRegistrationTables < ActiveRecord::Migration[8.1]
  def change
    create_table :business_registration_links do |t|
      t.references :business,   null: false, foreign_key: true, index: true
      t.references :branch,     foreign_key: true, index: true
      t.string     :token_digest, null: false
      t.text       :token,        null: false
      t.references :created_by, null: false, foreign_key: { to_table: :users }
      t.references :revoked_by, foreign_key: { to_table: :users }
      t.datetime   :revoked_at
      t.timestamps
    end
    add_index :business_registration_links, :token_digest, unique: true
    add_index :business_registration_links, :business_id, unique: true,
              where: "revoked_at IS NULL AND branch_id IS NULL",
              name: "index_business_registration_links_one_active_per_business"
    add_check_constraint :business_registration_links, "(revoked_at IS NULL) = (revoked_by_id IS NULL)",
                         name: "business_registration_links_revocation_pair"

    create_table :registration_requests do |t|
      t.references :business,          null: false, foreign_key: true, index: false
      t.references :registration_link, null: false, foreign_key: { to_table: :business_registration_links }
      t.string     :status,            null: false, default: "pending_review"
      t.string     :first_name
      t.string     :last_name
      t.string     :phone_number
      t.string     :email
      t.string     :contact_digest
      t.string     :verified_channel,  null: false
      t.datetime   :contact_verified_at, null: false
      t.string     :submitted_ip_digest
      t.references :reviewed_by, foreign_key: { to_table: :users }
      t.datetime   :reviewed_at
      t.text       :decision_note
      t.references :user, foreign_key: true
      t.datetime   :expires_at,        null: false
      t.datetime   :redacted_at
      t.timestamps
    end
    add_index :registration_requests, [ :business_id, :status, :created_at ]
    add_index :registration_requests, [ :business_id, :contact_digest ], unique: true,
              where: "status = 'pending_review'", name: "index_registration_requests_one_open_per_contact"
    add_index :registration_requests, [ :business_id, :contact_digest, :reviewed_at ],
              name: "index_registration_requests_on_reapply_lookup"
    add_index :registration_requests, [ :status, :expires_at ]
    add_check_constraint :registration_requests, "status IN ('pending_review', 'approved', 'rejected', 'expired')",
                         name: "registration_requests_status_check"
    add_check_constraint :registration_requests, "verified_channel IN ('sms', 'whatsapp', 'email')",
                         name: "registration_requests_channel_check"
    add_check_constraint :registration_requests,
                         "redacted_at IS NOT NULL OR (phone_number IS NOT NULL OR email IS NOT NULL)",
                         name: "registration_requests_contact_present"
    add_check_constraint :registration_requests,
                         "redacted_at IS NOT NULL OR (first_name IS NOT NULL AND last_name IS NOT NULL AND contact_digest IS NOT NULL)",
                         name: "registration_requests_unredacted_complete"
    add_check_constraint :registration_requests,
                         "status <> 'approved' OR (user_id IS NOT NULL AND reviewed_by_id IS NOT NULL)",
                         name: "registration_requests_approved_has_user"
    add_check_constraint :registration_requests,
                         "status <> 'rejected' OR redacted_at IS NOT NULL OR (reviewed_by_id IS NOT NULL AND decision_note IS NOT NULL)",
                         name: "registration_requests_rejected_has_note"
  end
end
