# API token authentication (PR #223 design, decisions T-1…T-7; slice T1).
#
# api_sessions       — one row per sign-in on a device (a token family).
# api_access_tokens  — 15-minute bearer tokens (T-1); keyed HMAC digests only.
# api_refresh_tokens — single-use rotation chain; unique (session, generation).
#   replay_payload holds the AR-encrypted token pair issued by a refresh for the
#   10-second grace window of T-2 (a retry of the same refresh token returns the
#   same result) and is cleared afterwards.
#
# Plaintext tokens are never stored. All three tables are `direct` tenant tables
# (NOT NULL business_id). Additive only.
class CreateApiTokenTables < ActiveRecord::Migration[8.1]
  def change
    create_table :api_sessions do |t|
      t.uuid       :public_id,              null: false
      t.references :business,               null: false, foreign_key: true, index: false
      t.references :user,                   null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string     :credential_fingerprint, null: false
      t.string     :device_name,            limit: 100
      t.string     :device_platform,        null: false, default: "other"
      t.string     :app_version,            limit: 32
      t.string     :client_install_digest
      t.datetime   :last_used_at
      t.inet       :last_used_ip
      t.datetime   :absolute_expires_at,    null: false
      t.datetime   :idle_expires_at,        null: false
      t.datetime   :revoked_at
      t.string     :revoked_reason
      t.references :revoked_by,             foreign_key: { to_table: :users, on_delete: :nullify }, index: false
      t.timestamps
    end
    add_index :api_sessions, :public_id, unique: true
    add_index :api_sessions, [ :user_id, :revoked_at ]
    add_index :api_sessions, [ :business_id, :user_id ]
    add_index :api_sessions, [ :user_id, :client_install_digest ], unique: true,
              where: "revoked_at IS NULL AND client_install_digest IS NOT NULL",
              name: "index_api_sessions_one_live_per_install"
    add_check_constraint :api_sessions, "device_platform IN ('ios', 'android', 'web', 'other')",
                         name: "api_sessions_device_platform_check"
    add_check_constraint :api_sessions,
                         "revoked_reason IS NULL OR revoked_reason IN ('logout', 'logout_all', 'admin_revoked', 'refresh_reuse', " \
                         "'password_changed', 'deactivated', 'deleted', 'session_limit', 'replaced_by_login')",
                         name: "api_sessions_revoked_reason_check"
    add_check_constraint :api_sessions, "(revoked_at IS NULL) = (revoked_reason IS NULL)",
                         name: "api_sessions_revocation_pair"

    create_table :api_access_tokens do |t|
      t.references :api_session,    null: false, foreign_key: { on_delete: :cascade }
      t.references :business,       null: false, foreign_key: true, index: false
      t.string     :token_digest,   null: false, limit: 64
      t.integer    :digest_version, null: false, limit: 2, default: 1
      t.datetime   :expires_at,     null: false
      t.datetime   :created_at,     null: false
    end
    add_index :api_access_tokens, :token_digest, unique: true
    add_index :api_access_tokens, :expires_at

    create_table :api_refresh_tokens do |t|
      t.references :api_session,    null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :business,       null: false, foreign_key: true, index: false
      t.string     :token_digest,   null: false, limit: 64
      t.integer    :digest_version, null: false, limit: 2, default: 1
      t.integer    :generation,     null: false
      t.datetime   :expires_at,     null: false
      t.datetime   :used_at
      t.references :replaced_by,    foreign_key: { to_table: :api_refresh_tokens }, index: false
      t.text       :replay_payload
      t.datetime   :created_at,     null: false
    end
    add_index :api_refresh_tokens, :token_digest, unique: true
    add_index :api_refresh_tokens, [ :api_session_id, :generation ], unique: true
    add_index :api_refresh_tokens, :used_at, where: "replay_payload IS NOT NULL",
              name: "index_api_refresh_tokens_pending_replay_cleanup"
  end
end
