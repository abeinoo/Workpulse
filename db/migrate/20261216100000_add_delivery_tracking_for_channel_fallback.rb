# Delivery tracking for the approved OTP channel policy (2026-12-16): WhatsApp
# by default, automatic SMS fallback only on a definitive WhatsApp failure.
# docs/architecture/otp_channel_fallback.md.
#
# messaging_deliveries (append-only; every attempt is still one new row):
#   provider_message_id — the provider's id for the accepted message; status
#                         callbacks are matched to the delivery through it;
#   idempotency_key     — one per provider send (sent to the provider too), so a
#                         repeated send can never create a second row or charge;
#   failure_kind        — recipient (e.g. not on WhatsApp: never trips the
#                         channel's circuit breaker) | provider | transient;
#   fallback_of_id      — the failed delivery this one falls back from; at most
#                         one fallback per failed delivery (unique);
#   fallback_reason     — sanitized, e.g. "whatsapp_recipient".
# messaging_delivery_events (new, append-only): one row per provider status
#   callback; (provider, provider_event_id) is unique, so a duplicate callback
#   records nothing. No body, no destination, no code.
# verification_challenges (state of the CURRENT code's delivery):
#   delivery_channel, delivery_state (queued | submitted | delivered | failed),
#   last_delivery_id, deliveries_count (idempotency sequence), fallback_at,
#   fallback_reason.
#
# Nothing here stores a code or a destination; codes stay HMAC-only.
#
# Locking (same pattern as 20261210120000). Each step commits on its own, under
# LOCK_TIMEOUT so a step never queues behind a long transaction:
#   1. ADD COLUMN (nullable, or a constant default) — catalog-only, ACCESS
#      EXCLUSIVE for milliseconds;
#   2. CHECK / FOREIGN KEY … NOT VALID — catalog-only, no scan;
#   3. VALIDATE CONSTRAINT — SHARE UPDATE EXCLUSIVE: blocks neither reads nor
#      writes (every new column is NULL, so the scan finds nothing);
#   4. unique partial indexes CONCURRENTLY — no lock that blocks writes.
# The new table is created empty with its indexes.
#
# Re-runnable: every step is skipped when already done; a failed concurrent
# index build is refused (DROP INDEX CONCURRENTLY IF EXISTS <name>; rerun).
# No backfill: existing rows keep NULL / 0 and old challenges read as "unknown
# delivery state". Old application code never reads these columns.
class AddDeliveryTrackingForChannelFallback < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  LOCK_TIMEOUT = "5s".freeze

  DELIVERY_COLUMNS = {
    provider_message_id: :string,
    idempotency_key:     :string,
    failure_kind:        :string,
    fallback_of_id:      :bigint,
    fallback_reason:     :string
  }.freeze

  CHALLENGE_COLUMNS = {
    delivery_channel: :string,
    delivery_state:   :string,
    last_delivery_id: :bigint,
    fallback_at:      :datetime,
    fallback_reason:  :string
  }.freeze

  FAILURE_KINDS = "('recipient', 'provider', 'transient')".freeze

  CHECKS = {
    "messaging_deliveries_failure_kind_check" =>
      [ :messaging_deliveries, "failure_kind IS NULL OR failure_kind IN #{FAILURE_KINDS}" ],
    "verification_challenges_delivery_channel_check" =>
      [ :verification_challenges, "delivery_channel IS NULL OR delivery_channel IN ('sms', 'whatsapp', 'email')" ],
    "verification_challenges_delivery_state_check" =>
      [ :verification_challenges, "delivery_state IS NULL OR delivery_state IN ('queued', 'submitted', 'delivered', 'failed')" ],
    "verification_challenges_deliveries_count_check" =>
      [ :verification_challenges, "deliveries_count >= 0" ]
  }.freeze

  FOREIGN_KEYS = {
    "fk_messaging_deliveries_fallback_of" =>
      [ :messaging_deliveries, :fallback_of_id ],
    "fk_verification_challenges_last_delivery" =>
      [ :verification_challenges, :last_delivery_id ]
  }.freeze

  INDEXES = {
    "index_messaging_deliveries_on_provider_message_id" =>
      [ :messaging_deliveries, [ :provider, :provider_message_id ], "provider_message_id IS NOT NULL" ],
    "index_messaging_deliveries_on_idempotency_key" =>
      [ :messaging_deliveries, [ :idempotency_key ], "idempotency_key IS NOT NULL" ],
    "index_messaging_deliveries_on_fallback_of_id" =>
      [ :messaging_deliveries, [ :fallback_of_id ], "fallback_of_id IS NOT NULL" ],
    "index_verification_challenges_on_last_delivery_id" =>
      [ :verification_challenges, [ :last_delivery_id ], "last_delivery_id IS NOT NULL" ]
  }.freeze

  def up
    with_lock_timeout do
      DELIVERY_COLUMNS.each { |name, type| add_column :messaging_deliveries, name, type unless column_exists?(:messaging_deliveries, name) }
      CHALLENGE_COLUMNS.each { |name, type| add_column :verification_challenges, name, type unless column_exists?(:verification_challenges, name) }
      unless column_exists?(:verification_challenges, :deliveries_count)
        add_column :verification_challenges, :deliveries_count, :integer, null: false, default: 0
      end

      CHECKS.each do |name, (table, expression)|
        add_check_constraint table, expression, name: name, validate: false unless constraint_exists?(name)
      end
      FOREIGN_KEYS.each do |name, (table, column)|
        next if constraint_exists?(name)

        # Retention (12 months) deletes deliveries in batches; a reference to a
        # deleted delivery becomes NULL instead of blocking the deletion.
        add_foreign_key table, :messaging_deliveries, column: column, name: name, on_delete: :nullify, validate: false
      end
    end

    CHECKS.each_key { |name| validate_constraint_unless_valid(name) }
    FOREIGN_KEYS.each_key { |name| validate_constraint_unless_valid(name) }

    INDEXES.each do |name, (table, columns, where)|
      add_index table, columns, name: name, unique: true, where: where, algorithm: :concurrently unless index_name_exists?(table, name)
      ensure_valid_index!(name)
    end

    create_events_table unless table_exists?(:messaging_delivery_events)
  end

  def down
    drop_table :messaging_delivery_events, if_exists: true
    INDEXES.each { |name, (table, _c, _w)| remove_index table, name: name, algorithm: :concurrently, if_exists: true }
    with_lock_timeout do
      FOREIGN_KEYS.each { |name, (table, _c)| remove_foreign_key table, name: name if constraint_exists?(name) }
      CHECKS.each { |name, (table, _e)| remove_check_constraint table, name: name if constraint_exists?(name) }
      (CHALLENGE_COLUMNS.keys + [ :deliveries_count ]).each { |c| remove_column :verification_challenges, c, if_exists: true }
      DELIVERY_COLUMNS.each_key { |c| remove_column :messaging_deliveries, c, if_exists: true }
    end
  end

  private

  def create_events_table
    create_table :messaging_delivery_events do |t|
      t.bigint   :delivery_id,       null: false
      t.string   :provider,          null: false
      t.string   :provider_event_id, null: false
      t.string   :status,            null: false
      t.string   :failure_kind
      t.string   :error_code
      t.datetime :occurred_at,       null: false
      t.datetime :created_at,        null: false
    end
    # Events belong to their delivery and leave with it at retention.
    add_foreign_key :messaging_delivery_events, :messaging_deliveries, column: :delivery_id, on_delete: :cascade,
                                                                       name: "fk_messaging_delivery_events_delivery"
    add_index :messaging_delivery_events, [ :provider, :provider_event_id ], unique: true,
              name: "index_messaging_delivery_events_on_provider_event"
    add_index :messaging_delivery_events, :delivery_id
    add_check_constraint :messaging_delivery_events, "status IN ('accepted', 'delivered', 'read', 'failed')",
                         name: "messaging_delivery_events_status_check"
    add_check_constraint :messaging_delivery_events, "failure_kind IS NULL OR failure_kind IN #{FAILURE_KINDS}",
                         name: "messaging_delivery_events_failure_kind_check"
  end

  def with_lock_timeout
    execute("SET lock_timeout = '#{LOCK_TIMEOUT}'")
    yield
  ensure
    execute("RESET lock_timeout")
  end

  def constraint_exists?(name)
    select_value("SELECT 1 FROM pg_constraint WHERE conname = #{connection.quote(name)}").present?
  end

  def validate_constraint_unless_valid(name)
    row = select_one("SELECT conrelid::regclass::text AS table_name, convalidated FROM pg_constraint WHERE conname = #{connection.quote(name)}")
    return if row.nil? || [ true, "t" ].include?(row["convalidated"])

    execute("ALTER TABLE #{quote_table_name(row['table_name'])} VALIDATE CONSTRAINT #{quote_column_name(name)}")
  end

  def ensure_valid_index!(name)
    valid = select_value(<<~SQL.squish)
      SELECT i.indisvalid FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid WHERE c.relname = #{connection.quote(name)}
    SQL
    return if [ true, "t" ].include?(valid)

    raise "index #{name} is INVALID (a failed concurrent build): DROP INDEX CONCURRENTLY IF EXISTS #{name}; then rerun"
  end
end
