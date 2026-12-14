# Biometric device tokens: store a digest next to the token (expand step).
#
# biometric_devices.token_digest = hex(SHA-256(token)) — the same value as
# BiometricDevice.digest(token) — so devices are looked up by digest instead of
# by the plaintext token. Every installed device keeps working with its current
# token: the digest is computed from it.
#
# Steps, each committed on its own (no DDL transaction):
#   1. ADD COLUMN token_digest (nullable, no default) — catalog-only; ACCESS
#      EXCLUSIVE for milliseconds, bounded by LOCK_TIMEOUT so it never queues
#      behind a long transaction;
#   2. backfill: one UPDATE of the rows whose digest is still NULL (one row per
#      device, so the table is small; row locks only). Computed in SQL with
#      PostgreSQL's built-in sha256() (PostgreSQL 11+);
#   3. unique index built CONCURRENTLY (writes continue). A failed concurrent
#      build leaves an INVALID index; this migration refuses to continue past
#      one. Recover with: DROP INDEX CONCURRENTLY IF EXISTS <name>; then rerun.
#
# Re-runnable: each step is skipped when already done; the backfill only fills
# NULL digests. Reversible without data loss: `down` drops the index and the
# column; the plaintext `token` column is untouched by this migration.
#
# Removing the plaintext column is a separate, later migration that needs its
# own approval.
class AddTokenDigestToBiometricDevices < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  LOCK_TIMEOUT = "5s".freeze
  INDEX_NAME = "index_biometric_devices_on_token_digest".freeze

  BACKFILL_SQL = <<~SQL.squish.freeze
    UPDATE biometric_devices
       SET token_digest = encode(sha256(convert_to(token, 'UTF8')), 'hex')
     WHERE token_digest IS NULL
  SQL

  def up
    with_lock_timeout { add_column :biometric_devices, :token_digest, :string, if_not_exists: true }
    execute BACKFILL_SQL
    unless index_name_exists?(:biometric_devices, INDEX_NAME)
      add_index :biometric_devices, :token_digest, unique: true, name: INDEX_NAME, algorithm: index_algorithm
    end
    ensure_valid!(INDEX_NAME)
  end

  def down
    remove_index :biometric_devices, name: INDEX_NAME, algorithm: index_algorithm, if_exists: true
    with_lock_timeout { remove_column :biometric_devices, :token_digest, if_exists: true }
  end

  private

  # CONCURRENTLY cannot run inside a transaction. A real run has none
  # (disable_ddl_transaction!); the migration spec runs inside the example's
  # transaction and builds the index plainly.
  def index_algorithm
    connection.transaction_open? ? nil : :concurrently
  end

  def ensure_valid!(name)
    valid = select_value(<<~SQL.squish)
      SELECT i.indisvalid FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid WHERE c.relname = #{connection.quote(name)}
    SQL
    return if [ true, "t" ].include?(valid)

    raise "index #{name} is INVALID (a failed concurrent build): DROP INDEX CONCURRENTLY IF EXISTS #{name}; then rerun"
  end

  def with_lock_timeout
    previous = connection.select_value("SHOW lock_timeout")
    execute "SET lock_timeout = '#{LOCK_TIMEOUT}'"
    yield
  ensure
    execute "SET lock_timeout = #{connection.quote(previous)}" if previous
  end
end
