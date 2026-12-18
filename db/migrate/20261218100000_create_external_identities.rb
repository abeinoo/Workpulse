# Google Sign-In (docs/architecture/google_sign_in.md; owner decisions G-1…G-6,
# 2026-12-18).
#
# external_identities — one external (OIDC) identity linked to one user.
#   * identified by (provider, subject) — Google's stable `sub`; the email is
#     display-only and never used for lookup;
#   * at most one LIVE link per (provider, subject) and per (user, provider)
#     — partial unique indexes, the final guard against concurrent linking;
#   * unlinking is soft (unlinked_at / unlinked_by_id): the row stays as part
#     of the audit trail and its indexes free the subject for a new link;
#   * the row's business is always the user's business — composite foreign key
#     onto users (id, business_id), the same-business pattern of
#     permission_role_branch_scopes. Adds the unique index users (id, business_id)
#     it needs (users.id is already unique, so no existing row can violate it).
#
# external_identity_nonces — single-use OIDC nonces (10 minutes) issued before a
#   Google sign-in or link. Only a keyed HMAC digest of the nonce is stored; a
#   link nonce carries a keyed digest of the requesting user (no user FK, no
#   business data — infrastructure table). Consumed by one conditional UPDATE.
#
# Additive only: no existing row or column changes.
class CreateExternalIdentities < ActiveRecord::Migration[8.1]
  def change
    add_index :users, %i[id business_id], unique: true, name: "index_users_on_id_and_business_id"

    create_table :external_identities do |t|
      t.bigint     :business_id,     null: false
      t.bigint     :user_id,         null: false
      t.string     :provider,        null: false
      t.string     :subject,         null: false, limit: 255
      t.string     :email
      t.datetime   :linked_at,       null: false
      t.datetime   :last_sign_in_at
      t.datetime   :unlinked_at
      t.references :unlinked_by,     foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
    end
    add_index :external_identities, %i[provider subject], unique: true, where: "unlinked_at IS NULL",
              name: "index_external_identities_one_live_per_subject"
    add_index :external_identities, %i[user_id provider], unique: true, where: "unlinked_at IS NULL",
              name: "index_external_identities_one_live_per_user"
    add_index :external_identities, %i[user_id business_id], name: "index_external_identities_on_user_and_business"
    add_index :external_identities, :business_id
    add_check_constraint :external_identities, "provider IN ('google')", name: "external_identities_provider_check"
    add_check_constraint :external_identities, "subject <> ''", name: "external_identities_subject_present"
    add_check_constraint :external_identities, "unlinked_by_id IS NULL OR unlinked_at IS NOT NULL",
                         name: "external_identities_unlink_pair"

    add_foreign_key :external_identities, :businesses
    add_foreign_key :external_identities, :users,
                    column: %i[user_id business_id], primary_key: %i[id business_id],
                    on_delete: :cascade, name: "fk_external_identities_user_same_business"

    create_table :external_identity_nonces do |t|
      t.string   :nonce_digest, null: false, limit: 64
      t.string   :purpose,      null: false
      t.string   :user_binding, limit: 64
      t.datetime :expires_at,   null: false
      t.datetime :consumed_at
      t.datetime :created_at,   null: false
    end
    add_index :external_identity_nonces, :nonce_digest, unique: true
    add_index :external_identity_nonces, :expires_at
    add_check_constraint :external_identity_nonces, "purpose IN ('sign_in', 'link')",
                         name: "external_identity_nonces_purpose_check"
    add_check_constraint :external_identity_nonces, "(purpose = 'link') = (user_binding IS NOT NULL)",
                         name: "external_identity_nonces_link_binding"
  end
end
