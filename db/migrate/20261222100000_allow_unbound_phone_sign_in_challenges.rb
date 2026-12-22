# M-P2 — phone sign-in proves the number first (owner decision 2026-12-22,
# docs/architecture/phone_otp_sign_in.md §2.12; proposal:
# docs/architecture/phone_otp_migration_proposal.md §14).
#
# A real phone sign-in code is now sent to a number that no eligible account
# holds. Its challenge is UNBOUND: no subject, no business and no generations,
# and it can never sign anybody in (it leads to an account outcome only). M-P1's
# CHECK allowed a real phone sign-in challenge only with all three generations.
# This replaces that one CHECK, under the same name, by a strictly looser one:
#
#   real phone sign-in → three generations (bound, as before)
#                        OR none, with no subject and no business (unbound);
#   anything else      → no generations (as before).
#
# Every row valid under M-P1 stays valid, so VALIDATE cannot fail. No column,
# no data, no rewrite. Locks: ACCESS EXCLUSIVE on verification_challenges for
# the DROP + ADD … NOT VALID only (catalog change, no scan, lock_timeout 5 s);
# VALIDATE takes SHARE UPDATE EXCLUSIVE (reads and writes continue).
#
# down: restores M-P1's CHECK; refused while an unbound real phone sign-in
# challenge exists (it would violate it). Run only with explicit owner approval,
# after M-P1 (the order of the versions).
class AllowUnboundPhoneSignInChallenges < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  TABLE = "verification_challenges".freeze
  NAME  = "verification_challenges_phone_sign_in_generations".freeze
  LOCK_TIMEOUT = "5s".freeze
  REAL_PHONE_SIGN_IN = "purpose = 'sign_in' AND channel IN ('sms','whatsapp') AND NOT decoy".freeze

  M_P1_EXPRESSION = <<~SQL.squish.freeze
    num_nonnulls(feature_generation, business_generation, user_generation) = CASE WHEN #{REAL_PHONE_SIGN_IN} THEN 3 ELSE 0 END
  SQL

  EXPRESSION = <<~SQL.squish.freeze
    CASE WHEN #{REAL_PHONE_SIGN_IN}
      THEN num_nonnulls(feature_generation, business_generation, user_generation) = 3
        OR (num_nonnulls(feature_generation, business_generation, user_generation) = 0
            AND subject_id IS NULL AND subject_type IS NULL AND business_id IS NULL)
      ELSE num_nonnulls(feature_generation, business_generation, user_generation) = 0
    END
  SQL

  def up = replace_check(EXPRESSION)

  # Under ACCESS EXCLUSIVE before the count: a row written between the count
  # and the swap would otherwise break the restored CHECK.
  def down
    replace_check(M_P1_EXPRESSION) do
      execute("LOCK TABLE public.#{TABLE} IN ACCESS EXCLUSIVE MODE")
      unbound = select_value(<<~SQL.squish).to_i
        SELECT count(*) FROM public.#{TABLE}
         WHERE #{REAL_PHONE_SIGN_IN} AND num_nonnulls(feature_generation, business_generation, user_generation) = 0
      SQL
      next unless unbound.positive?

      raise ActiveRecord::IrreversibleMigration,
            "#{unbound} unbound phone sign-in challenge(s) exist; M-P1's CHECK would refuse them (proposal §14.5)"
    end
  end

  private

  def replace_check(expression)
    execute("SET lock_timeout = '#{LOCK_TIMEOUT}'")
    transaction do
      yield if block_given?
      execute("ALTER TABLE public.#{TABLE} DROP CONSTRAINT IF EXISTS #{NAME}")
      execute("ALTER TABLE public.#{TABLE} ADD CONSTRAINT #{NAME} CHECK (#{expression}) NOT VALID")
    end
    execute("ALTER TABLE public.#{TABLE} VALIDATE CONSTRAINT #{NAME}")
  ensure
    execute("RESET lock_timeout")
  end
end
