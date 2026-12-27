# Account invitations (owner-approved 2026-12-27; docs/architecture/account_invitations.md).
#
# One row per invitation link an administrator issued for an existing,
# pending employee account. The link's token is never stored: token_digest is
# a keyed HMAC of it. email_digest / phone_digest are keyed HMACs of the exact
# contacts stored on the account when the invitation was issued (NULL when
# blank); a later change of either invalidates the invitation.
#
# States (derived from the columns, never a status flag):
#   issued           — created_at; open while used_at, revoked_at are NULL and expires_at is ahead;
#   opened           — opened_at (first opening; opening never activates);
#   contact verified — contact_verified_at + verification_method, and a short-lived
#                      activation grant (grant_digest, grant_expires_at) bound to this row;
#   activated        — used_at (single use; users.activated_at is set in the same transaction);
#   revoked          — revoked_at + revoke_reason (+ revoked_by when an administrator did it).
#
# email_challenge_digest: keyed HMAC of the public id of the one-time-code
# challenge started for this invitation (only that challenge can verify it;
# Verification's tables stay private to Verification).
#
# One open invitation per account and at most one used invitation per account
# (partial unique indexes); the checks keep the states consistent.
class CreateAccountInvitations < ActiveRecord::Migration[8.1]
  def change
    create_table :account_invitations do |t|
      t.references :business,   null: false, foreign_key: true
      t.references :user,       null: false, foreign_key: true, index: false
      t.references :created_by, null: false, foreign_key: { to_table: :users }
      t.string   :token_digest, null: false
      t.string   :email_digest
      t.string   :phone_digest
      t.datetime :expires_at, null: false
      t.datetime :opened_at
      t.string   :email_challenge_digest
      t.datetime :contact_verified_at
      t.string   :verification_method
      t.string   :grant_digest
      t.datetime :grant_expires_at
      t.datetime :used_at
      t.datetime :revoked_at
      t.string   :revoke_reason
      t.references :revoked_by, foreign_key: { to_table: :users }
      t.timestamps
    end

    add_index :account_invitations, :token_digest, unique: true
    add_index :account_invitations, :user_id
    add_index :account_invitations, :user_id, unique: true, where: "used_at IS NULL AND revoked_at IS NULL",
                                              name: "index_account_invitations_one_open_per_user"
    add_index :account_invitations, :user_id, unique: true, where: "used_at IS NOT NULL",
                                              name: "index_account_invitations_one_used_per_user"

    add_check_constraint :account_invitations, "verification_method IS NULL OR verification_method IN ('email_code', 'google')",
                         name: "account_invitations_verification_method_check"
    add_check_constraint :account_invitations,
                         "revoke_reason IS NULL OR revoke_reason IN ('superseded', 'revoked', 'deactivated', 'contact_changed')",
                         name: "account_invitations_revoke_reason_check"
    add_check_constraint :account_invitations, "(revoked_at IS NULL) = (revoke_reason IS NULL)",
                         name: "account_invitations_revoked_has_reason"
    add_check_constraint :account_invitations, "used_at IS NULL OR revoked_at IS NULL",
                         name: "account_invitations_used_or_revoked"
    add_check_constraint :account_invitations, "(contact_verified_at IS NULL) = (verification_method IS NULL)",
                         name: "account_invitations_verified_has_method"
    add_check_constraint :account_invitations, "grant_digest IS NULL OR (contact_verified_at IS NOT NULL AND grant_expires_at IS NOT NULL)",
                         name: "account_invitations_grant_needs_verification"
    add_check_constraint :account_invitations, "used_at IS NULL OR contact_verified_at IS NOT NULL",
                         name: "account_invitations_used_needs_verification"
    add_check_constraint :account_invitations, "expires_at > created_at",
                         name: "account_invitations_expiry_after_creation"
  end
end
