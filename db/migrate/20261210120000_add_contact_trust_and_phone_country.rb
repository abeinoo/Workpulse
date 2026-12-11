# Contact trust states (OTP TQ-1, D2, D12) and the business phone country (D13).
# docs/architecture/otp_verification_architecture.md §5.4–5.5, §6.
#
# users.<contact>_status: legacy | unverified | verified (NULL when the contact
# is NULL or empty). Every contact that exists when this runs is backfilled as
# `legacy`: it may be used for password recovery (D2) until it is verified.
# Contacts added or changed afterwards become `unverified` (User model invariant).
# businesses.phone_country: ISO 3166-1 alpha-2, nullable, no default — while
# NULL, national-format numbers cannot be delivered to.
#
# Locking (migration safety review 2026-12-11). The first version ran in ONE
# transaction, so the ACCESS EXCLUSIVE lock of ADD COLUMN on `users` was held
# through two full-table CHECK scans and the whole backfill, blocking every read
# and write of `users` (every sign-in and authenticated request). Now each step
# commits on its own:
#   1. ADD COLUMN (nullable, no default)  — catalog-only, ACCESS EXCLUSIVE for
#      milliseconds, bounded by LOCK_TIMEOUT so it never queues behind a long
#      transaction and stalls the application;
#   2. ADD CONSTRAINT … CHECK … NOT VALID — catalog-only, no scan;
#   3. backfill in batches of BATCH_SIZE rows, each its own short transaction
#      holding only the rows it updates;
#   4. VALIDATE CONSTRAINT — SHARE UPDATE EXCLUSIVE: scans, but blocks neither
#      reads nor writes.
# The resulting schema is identical to the first version's (same columns, same
# constraint names and expressions, all constraints validated), and the backfill
# predicate is unchanged.
#
# Re-runnable: every step is skipped when already done and the backfill only
# fills NULL statuses, so a failed run (e.g. lock timeout) is simply run again.
# Old application code keeps working throughout (it never reads these columns);
# new code refuses to boot until this migration is recorded
# (Deployment::PendingMigrationGuard).
class AddContactTrustAndPhoneCountry < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  STATES = "('legacy', 'unverified', 'verified')".freeze
  LOCK_TIMEOUT = "5s".freeze
  BATCH_SIZE = 1_000

  USER_CHECKS = {
    "users_phone_number_status_check" => "phone_number_status IS NULL OR phone_number_status IN #{STATES}",
    "users_email_status_check"        => "email_status IS NULL OR email_status IN #{STATES}"
  }.freeze
  BUSINESS_CHECK_NAME = "businesses_phone_country_format".freeze
  BUSINESS_CHECK      = "phone_country IS NULL OR phone_country ~ '^[A-Z]{2}$'".freeze

  # One batch of the legacy backfill for a contact column (phone_number /
  # email): at most `limit` rows whose contact is present and whose status is
  # still NULL. Returns the number of rows updated; 0 when done.
  def self.backfill_batch_sql(contact, limit: BATCH_SIZE)
    raise ArgumentError, "unknown contact column" unless %w[phone_number email].include?(contact.to_s)

    <<~SQL.squish
      UPDATE users SET #{contact}_status = 'legacy'
       WHERE id IN (SELECT id FROM users
                     WHERE #{contact} IS NOT NULL AND #{contact} <> '' AND #{contact}_status IS NULL
                     ORDER BY id LIMIT #{Integer(limit)})
    SQL
  end

  def up
    with_lock_timeout do
      add_column :users, :phone_number_status,      :string,   if_not_exists: true
      add_column :users, :email_status,             :string,   if_not_exists: true
      add_column :users, :phone_number_verified_at, :datetime, if_not_exists: true
      add_column :users, :email_verified_at,        :datetime, if_not_exists: true
      USER_CHECKS.each { |name, expression| add_check_constraint_once(:users, expression, name) }
    end

    %w[phone_number email].each { |contact| backfill(contact) }
    USER_CHECKS.each_key { |name| validate_check_constraint :users, name: name }

    with_lock_timeout do
      add_column :businesses, :phone_country, :string, limit: 2, if_not_exists: true
      add_check_constraint_once(:businesses, BUSINESS_CHECK, BUSINESS_CHECK_NAME)
    end
    validate_check_constraint :businesses, name: BUSINESS_CHECK_NAME
  end

  def down
    with_lock_timeout do
      remove_check_constraint :businesses, name: BUSINESS_CHECK_NAME, if_exists: true
      remove_column :businesses, :phone_country, if_exists: true
      USER_CHECKS.each_key { |name| remove_check_constraint :users, name: name, if_exists: true }
      %i[phone_number_status email_status phone_number_verified_at email_verified_at].each do |column|
        remove_column :users, column, if_exists: true
      end
    end
  end

  private

  # Adds the CHECK as NOT VALID unless a constraint of that NAME already exists.
  # Not `if_not_exists: true`: Rails matches an existing constraint on every
  # option given — including `validate: false` — so a constraint that is
  # already validated would not match and would be added a second time (a
  # re-run on a migrated schema failed with PG::DuplicateObject).
  def add_check_constraint_once(table, expression, name)
    return if check_constraint_exists?(table, name: name)

    add_check_constraint table, expression, name: name, validate: false
  end

  def backfill(contact)
    sql = self.class.backfill_batch_sql(contact)
    loop do
      updated = connection.exec_update(sql)
      say "#{contact}_status: #{updated} row(s) marked legacy", true if updated.positive?
      break if updated.zero?
    end
  end

  # Each DDL statement runs in its own implicit transaction (no DDL transaction);
  # the session lock_timeout bounds how long it may WAIT for its lock, so it can
  # never hold the application up behind a long-running transaction. On a
  # timeout the migration fails cleanly and is run again.
  def with_lock_timeout
    previous = connection.select_value("SHOW lock_timeout")
    execute "SET lock_timeout = '#{LOCK_TIMEOUT}'"
    yield
  ensure
    execute "SET lock_timeout = #{connection.quote(previous)}" if previous
  end
end
