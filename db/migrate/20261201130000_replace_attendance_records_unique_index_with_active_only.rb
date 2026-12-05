# Soft-deleted attendance records (deleted_at set) are history: kept for the
# audit trail, never restored or reused, and they must not block a new record.
# One ACTIVE record per employee and work date: the full unique index on
# (user_id, work_date) becomes a partial one WHERE deleted_at IS NULL. The
# non-unique lookup index idx_att_records_user_date is kept.
#
# Order (up): the partial index is built first, CONCURRENTLY (no write lock on
# attendance_records; the build waits for transactions already open), checked
# VALID, and only then is the full index dropped (CONCURRENTLY) — the table is
# never without the one-record guarantee. Re-runnable: a step already done is
# skipped.
#
# Recovering from a failed concurrent build: a CREATE INDEX CONCURRENTLY that
# fails (e.g. cancelled, or a duplicate inserted meanwhile on the way down)
# leaves the index behind marked INVALID — it enforces nothing for reads but is
# still maintained on writes. This migration refuses to continue past an
# invalid index. To recover:
#   SELECT c.relname, i.indisvalid FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
#    WHERE c.relname IN ('index_attendance_records_active_user_work_date',
#                        'index_attendance_records_on_user_id_and_work_date');
#   DROP INDEX CONCURRENTLY IF EXISTS <the invalid index>;
# then run the migration again.
#
# Rollback (down): restoring the FULL unique index is only possible while no
# employee / work date has more than one row — deleted ones included. Once a
# record has been re-created after a soft deletion that is no longer true, and
# down refuses (IrreversibleMigration) rather than deleting history.
class ReplaceAttendanceRecordsUniqueIndexWithActiveOnly < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  ACTIVE_INDEX = "index_attendance_records_active_user_work_date".freeze
  FULL_INDEX   = "index_attendance_records_on_user_id_and_work_date".freeze

  def up
    unless index_name_exists?(:attendance_records, ACTIVE_INDEX)
      add_index :attendance_records, %i[user_id work_date], unique: true, where: "deleted_at IS NULL",
                                                            name: ACTIVE_INDEX, algorithm: :concurrently
    end
    ensure_valid!(ACTIVE_INDEX)

    remove_index :attendance_records, name: FULL_INDEX, algorithm: :concurrently if index_name_exists?(:attendance_records, FULL_INDEX)
  end

  def down
    pairs = select_value(<<~SQL.squish).to_i
      SELECT count(*) FROM (SELECT 1 FROM attendance_records GROUP BY user_id, work_date HAVING count(*) > 1) duplicates
    SQL
    if pairs.positive?
      raise ActiveRecord::IrreversibleMigration,
            "#{pairs} employee / work date pair(s) have more than one attendance record (a soft-deleted record and " \
            "its replacement), so the full unique index cannot be restored. Soft-deleted records are history and " \
            "are never removed by a migration."
    end

    unless index_name_exists?(:attendance_records, FULL_INDEX)
      add_index :attendance_records, %i[user_id work_date], unique: true, name: FULL_INDEX, algorithm: :concurrently
    end
    ensure_valid!(FULL_INDEX)

    remove_index :attendance_records, name: ACTIVE_INDEX, algorithm: :concurrently if index_name_exists?(:attendance_records, ACTIVE_INDEX)
  end

  private

  # A concurrent build that failed leaves an INVALID index of that name.
  def ensure_valid!(name)
    valid = select_value(<<~SQL.squish)
      SELECT i.indisvalid FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid WHERE c.relname = #{connection.quote(name)}
    SQL
    return if [ true, "t" ].include?(valid)

    raise "Index #{name} is missing or INVALID (a failed concurrent build). Drop it with " \
          "DROP INDEX CONCURRENTLY IF EXISTS #{name}; and run the migration again."
  end
end
