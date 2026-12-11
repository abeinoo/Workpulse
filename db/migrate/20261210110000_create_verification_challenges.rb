# Verification challenges (OTP P2, docs/architecture/otp_verification_architecture.md §5.1).
#
# One row per one-time-code challenge. No plaintext code is ever stored:
# code_digest is HMAC-SHA256(app-derived key, public_id ‖ purpose ‖ code), NULL
# until the delivery job generates a code and reset on every resend (D8). The
# canonical destination is stored Active-Record-encrypted (TQ-6) only while the
# challenge can still deliver, and cleared at every terminal state.
# business_id is nullable: anonymous flows have no business yet, decoys never do.
# supersede_key_digest: what a repeated issue supersedes (the caller's lookup
# key — e.g. the typed identifier — or the destination); identical for real
# and decoy challenges (audit H1).
#
# Additive only. Retention: 12 months (D15, Verification::RetentionJob).
class CreateVerificationChallenges < ActiveRecord::Migration[8.1]
  def change
    create_table :verification_challenges do |t|
      t.uuid     :public_id,          null: false
      t.string   :purpose,            null: false
      t.string   :channel,            null: false
      t.string   :destination_digest, null: false
      t.string   :supersede_key_digest, null: false
      t.text     :destination
      t.string   :destination_hint,   null: false
      t.string   :subject_type
      t.bigint   :subject_id
      t.bigint   :business_id
      t.string   :locale,             null: false, default: "en"
      t.string   :code_digest
      t.datetime :code_issued_at
      t.datetime :code_expires_at
      t.integer  :attempts_count,     null: false, default: 0
      t.integer  :resends_count,      null: false, default: 0
      t.datetime :last_sent_at,       null: false
      t.string   :status,             null: false, default: "pending"
      t.string   :cancel_reason
      t.boolean  :decoy,              null: false, default: false
      t.datetime :verified_at
      t.datetime :consumed_at
      t.timestamps
    end
    add_foreign_key :verification_challenges, :businesses
    add_index :verification_challenges, :public_id, unique: true
    # One pending challenge per purpose and destination, and per purpose and
    # supersede key — for real AND decoy challenges alike (audit H1: a new issue
    # supersedes the previous one identically on both paths).
    add_index :verification_challenges, [ :purpose, :destination_digest ], unique: true,
              where: "status = 'pending'",
              name: "index_verification_challenges_one_pending_per_destination"
    add_index :verification_challenges, [ :purpose, :supersede_key_digest ], unique: true,
              where: "status = 'pending'",
              name: "index_verification_challenges_one_pending_per_supersede_key"
    add_index :verification_challenges, [ :subject_type, :subject_id, :status ],
              name: "index_verification_challenges_on_subject_and_status"
    add_index :verification_challenges, [ :status, :created_at ]
    add_index :verification_challenges, :business_id
    add_index :verification_challenges, :created_at
    add_check_constraint :verification_challenges,
                         "purpose IN ('account_activation', 'password_recovery', 'contact_verification', 'contact_change', 'registration')",
                         name: "verification_challenges_purpose_check"
    add_check_constraint :verification_challenges, "channel IN ('sms', 'whatsapp', 'email')",
                         name: "verification_challenges_channel_check"
    add_check_constraint :verification_challenges,
                         "status IN ('pending', 'verified', 'consumed', 'expired', 'locked', 'cancelled')",
                         name: "verification_challenges_status_check"
    add_check_constraint :verification_challenges, "attempts_count BETWEEN 0 AND 5",
                         name: "verification_challenges_attempts_check"
    add_check_constraint :verification_challenges, "resends_count BETWEEN 0 AND 3",
                         name: "verification_challenges_resends_check"
    add_check_constraint :verification_challenges, "decoy = false OR (destination IS NULL AND subject_id IS NULL)",
                         name: "verification_challenges_decoy_check"
  end
end
