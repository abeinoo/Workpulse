# Supporting indexes for the API token foreign keys that had none (migration
# safety review 2026-12-11). PostgreSQL does not index the referencing side of a
# foreign key; without these, every delete / key update on the referenced row
# makes PostgreSQL find referencing rows with a sequential scan:
#   api_refresh_tokens.replaced_by_id — self-reference: each refresh token
#     deleted by OrganizationAccess::ApiTokenRetentionJob (batches of 5 000)
#     scanned the whole table for rows pointing at it (≈ quadratic);
#   api_refresh_tokens.business_id, api_access_tokens.business_id — deleting a
#     business (tenant offboarding) scanned both token tables;
#   api_sessions.revoked_by_id (ON DELETE SET NULL) — deleting a user scanned
#     api_sessions to null the revoker.
#
# Forward-only and separate from 20261210140000 on purpose: an environment that
# already applied that migration still gets the indexes.
#
# Built CONCURRENTLY (no lock blocking writes; the build waits for transactions
# already open), so this migration runs outside a DDL transaction. Re-runnable:
# an index that already exists and is VALID is skipped. A failed concurrent build
# leaves an INVALID index behind; this migration refuses to continue past one.
# Recover with: DROP INDEX CONCURRENTLY IF EXISTS <name>; then run it again.
class AddApiTokenForeignKeyIndexes < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEXES = {
    "index_api_refresh_tokens_on_replaced_by_id" => [ :api_refresh_tokens, :replaced_by_id ],
    "index_api_refresh_tokens_on_business_id"    => [ :api_refresh_tokens, :business_id ],
    "index_api_access_tokens_on_business_id"     => [ :api_access_tokens,  :business_id ],
    "index_api_sessions_on_revoked_by_id"        => [ :api_sessions,       :revoked_by_id ]
  }.freeze

  def up
    INDEXES.each do |name, (table, column)|
      add_index table, column, name: name, algorithm: :concurrently unless index_name_exists?(table, name)
      ensure_valid!(name)
    end
  end

  def down
    INDEXES.each do |name, (table, _column)|
      remove_index table, name: name, algorithm: :concurrently, if_exists: true
    end
  end

  private

  def ensure_valid!(name)
    valid = select_value(<<~SQL.squish)
      SELECT i.indisvalid FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid WHERE c.relname = #{connection.quote(name)}
    SQL
    return if [ true, "t" ].include?(valid)

    raise "index #{name} is INVALID (a failed concurrent build): DROP INDEX CONCURRENTLY IF EXISTS #{name}; then rerun"
  end
end
