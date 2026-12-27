# Account invitations (owner-approved 2026-12-27; docs/architecture/account_invitations.md).
#
# users.activated_at — when a pre-created, passwordless account was activated
# through an administrator's invitation, after its holder proved a stored
# contact (email one-time code, or Google with the same verified email).
# Password login is deprecated, so activation can no longer be told by a
# password being set: User#pending_activation? becomes
# "activated_at IS NULL AND no password".
#
# Additive, nullable, no default, no backfill: every existing account keeps
# its current state (with a password: registered; without: pending).
class AddActivatedAtToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :activated_at, :datetime
  end
end
