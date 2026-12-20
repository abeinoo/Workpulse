# Email one-time-code sign-in (owner-approved authentication modernization,
# 2026-12-19; docs/architecture/authentication_modernization.md): adds the
# purpose "sign_in" to verification_challenges.purpose. Nothing else changes —
# no column, no index, no data.
#
# A CHECK constraint cannot be altered in place, so the wider list is added
# under a temporary name and then takes the original name:
#   1. ADD CONSTRAINT …_v2 CHECK (…) NOT VALID — catalog-only, ACCESS EXCLUSIVE
#      for milliseconds under LOCK_TIMEOUT;
#   2. VALIDATE CONSTRAINT …_v2 — SHARE UPDATE EXCLUSIVE: blocks neither reads
#      nor writes (every existing row already satisfies the wider list);
#   3. in one short transaction: DROP the old constraint and RENAME …_v2 to the
#      original name — catalog-only, ACCESS EXCLUSIVE for milliseconds.
# Between steps 1 and 3 both constraints exist; that is harmless (the old,
# narrower one still decides) and old application code never writes sign_in.
#
# Re-runnable: each step is skipped when already done. down restores the
# five-purpose list the same way, and refuses (no row is ever deleted) while
# any sign_in challenge exists.
class AllowSignInVerificationPurpose < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  LOCK_TIMEOUT = "5s".freeze
  TABLE = :verification_challenges
  NAME = "verification_challenges_purpose_check".freeze
  TEMPORARY = "verification_challenges_purpose_check_v2".freeze

  BEFORE = %w[account_activation password_recovery contact_verification contact_change registration].freeze
  AFTER  = (BEFORE + %w[sign_in]).freeze

  def up
    replace_purpose_check(AFTER)
  end

  def down
    if select_value("SELECT 1 FROM verification_challenges WHERE purpose = 'sign_in' LIMIT 1").present?
      raise ActiveRecord::IrreversibleMigration,
            "verification_challenges holds sign_in challenges; the five-purpose CHECK cannot be restored while they exist"
    end

    replace_purpose_check(BEFORE)
  end

  private

  def replace_purpose_check(purposes)
    expression = "purpose IN (#{purposes.map { |p| connection.quote(p) }.join(', ')})"
    return if current_purposes(NAME) == purposes.sort && !constraint_exists?(TEMPORARY)

    with_lock_timeout do
      add_check_constraint TABLE, expression, name: TEMPORARY, validate: false unless constraint_exists?(TEMPORARY)
    end
    execute("ALTER TABLE #{quote_table_name(TABLE)} VALIDATE CONSTRAINT #{quote_column_name(TEMPORARY)}") unless validated?(TEMPORARY)

    transaction do
      with_lock_timeout do
        execute("ALTER TABLE #{quote_table_name(TABLE)} DROP CONSTRAINT IF EXISTS #{quote_column_name(NAME)}")
        execute("ALTER TABLE #{quote_table_name(TABLE)} RENAME CONSTRAINT #{quote_column_name(TEMPORARY)} TO #{quote_column_name(NAME)}")
      end
    end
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

  def validated?(name)
    [ true, "t" ].include?(select_value("SELECT convalidated FROM pg_constraint WHERE conname = #{connection.quote(name)}"))
  end

  # The purposes a constraint currently allows, sorted (nil when absent).
  def current_purposes(name)
    definition = select_value("SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = #{connection.quote(name)}")
    definition&.scan(/'([a-z_]+)'/)&.flatten&.sort
  end
end
