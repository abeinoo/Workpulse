# Contact trust states (OTP TQ-1, D2, D12) and the business phone country (D13).
# docs/architecture/otp_verification_architecture.md §5.4–5.5, §6.
#
# users.<contact>_status: legacy | unverified | verified (NULL when the contact
# is NULL). Every contact that exists when this runs is backfilled as `legacy`:
# it may be used for password recovery (D2) until it is verified. Contacts
# added or changed afterwards become `unverified` (User model invariant).
# businesses.phone_country: ISO 3166-1 alpha-2, nullable, no default — while
# NULL, national-format numbers cannot be delivered to.
#
# Additive. The backfill only fills the new columns.
class AddContactTrustAndPhoneCountry < ActiveRecord::Migration[8.1]
  STATES = "('legacy', 'unverified', 'verified')".freeze

  def up
    change_table :users, bulk: true do |t|
      t.string   :phone_number_status
      t.string   :email_status
      t.datetime :phone_number_verified_at
      t.datetime :email_verified_at
    end
    add_check_constraint :users, "phone_number_status IS NULL OR phone_number_status IN #{STATES}",
                         name: "users_phone_number_status_check"
    add_check_constraint :users, "email_status IS NULL OR email_status IN #{STATES}",
                         name: "users_email_status_check"

    execute "UPDATE users SET phone_number_status = 'legacy' WHERE phone_number IS NOT NULL AND phone_number <> ''"
    execute "UPDATE users SET email_status = 'legacy' WHERE email IS NOT NULL AND email <> ''"

    add_column :businesses, :phone_country, :string, limit: 2
    add_check_constraint :businesses, "phone_country IS NULL OR phone_country ~ '^[A-Z]{2}$'",
                         name: "businesses_phone_country_format"
  end

  def down
    remove_check_constraint :businesses, name: "businesses_phone_country_format"
    remove_column :businesses, :phone_country
    remove_check_constraint :users, name: "users_email_status_check"
    remove_check_constraint :users, name: "users_phone_number_status_check"
    change_table :users, bulk: true do |t|
      t.remove :phone_number_status, :email_status, :phone_number_verified_at, :email_verified_at
    end
  end
end
