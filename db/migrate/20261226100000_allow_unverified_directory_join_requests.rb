# Directory join requests without contact verification (temporary, 2026-12-25,
# while OTP delivery is not operational).
#
# A directory request may now be stored WITHOUT a verified contact: its
# verified_channel and contact_verified_at stay NULL — never a made-up value —
# so nobody (reviewer, approval, audit) can mistake it for a verified one.
#
#   * registration_requests_link_verified — a LINK request still always has a
#     verified contact (unchanged rule for the invite-link route);
#   * registration_requests_verification_complete — channel and time are set
#     together or not at all.
#
# registration_request_profiles.email — the applicant's optional email, part of
# their application data (never verified, never a login until an administrator
# approves the request).
#
# Reversible only while no unverified request exists (down refuses otherwise).
class AllowUnverifiedDirectoryJoinRequests < ActiveRecord::Migration[8.1]
  LINK_VERIFIED = "registration_requests_link_verified".freeze
  COMPLETE = "registration_requests_verification_complete".freeze

  def up
    change_column_null :registration_requests, :verified_channel, true
    change_column_null :registration_requests, :contact_verified_at, true
    add_check_constraint :registration_requests,
                         "source <> 'link' OR (verified_channel IS NOT NULL AND contact_verified_at IS NOT NULL)",
                         name: LINK_VERIFIED
    add_check_constraint :registration_requests, "(verified_channel IS NULL) = (contact_verified_at IS NULL)",
                         name: COMPLETE
    add_column :registration_request_profiles, :email, :string
  end

  def down
    unverified = select_value("SELECT count(*) FROM registration_requests WHERE verified_channel IS NULL").to_i
    if unverified.positive?
      raise ActiveRecord::IrreversibleMigration, "#{unverified} unverified registration request(s) exist"
    end

    remove_column :registration_request_profiles, :email
    remove_check_constraint :registration_requests, name: COMPLETE
    remove_check_constraint :registration_requests, name: LINK_VERIFIED
    change_column_null :registration_requests, :contact_verified_at, false
    change_column_null :registration_requests, :verified_channel, false
  end
end
