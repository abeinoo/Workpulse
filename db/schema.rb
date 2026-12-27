# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_27_100100) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "account_invitations", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "user_id", null: false
    t.bigint "created_by_id", null: false
    t.string "token_digest", null: false
    t.string "email_digest"
    t.string "phone_digest"
    t.datetime "expires_at", null: false
    t.datetime "opened_at"
    t.string "email_challenge_digest"
    t.datetime "contact_verified_at"
    t.string "verification_method"
    t.string "grant_digest"
    t.datetime "grant_expires_at"
    t.datetime "used_at"
    t.datetime "revoked_at"
    t.string "revoke_reason"
    t.bigint "revoked_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id"], name: "index_account_invitations_on_business_id"
    t.index ["created_by_id"], name: "index_account_invitations_on_created_by_id"
    t.index ["revoked_by_id"], name: "index_account_invitations_on_revoked_by_id"
    t.index ["token_digest"], name: "index_account_invitations_on_token_digest", unique: true
    t.index ["user_id"], name: "index_account_invitations_on_user_id"
    t.index ["user_id"], name: "index_account_invitations_one_open_per_user", unique: true, where: "((used_at IS NULL) AND (revoked_at IS NULL))"
    t.index ["user_id"], name: "index_account_invitations_one_used_per_user", unique: true, where: "(used_at IS NOT NULL)"
    t.check_constraint "(contact_verified_at IS NULL) = (verification_method IS NULL)", name: "account_invitations_verified_has_method"
    t.check_constraint "(revoked_at IS NULL) = (revoke_reason IS NULL)", name: "account_invitations_revoked_has_reason"
    t.check_constraint "expires_at > created_at", name: "account_invitations_expiry_after_creation"
    t.check_constraint "grant_digest IS NULL OR contact_verified_at IS NOT NULL AND grant_expires_at IS NOT NULL", name: "account_invitations_grant_needs_verification"
    t.check_constraint "revoke_reason IS NULL OR (revoke_reason::text = ANY (ARRAY['superseded'::character varying, 'revoked'::character varying, 'deactivated'::character varying, 'contact_changed'::character varying]::text[]))", name: "account_invitations_revoke_reason_check"
    t.check_constraint "used_at IS NULL OR contact_verified_at IS NOT NULL", name: "account_invitations_used_needs_verification"
    t.check_constraint "used_at IS NULL OR revoked_at IS NULL", name: "account_invitations_used_or_revoked"
    t.check_constraint "verification_method IS NULL OR (verification_method::text = ANY (ARRAY['email_code'::character varying, 'google'::character varying]::text[]))", name: "account_invitations_verification_method_check"
  end

  create_table "active_storage_attachments", force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "advances", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "employee_request_id", null: false
    t.datetime "issued_at", null: false
    t.decimal "remaining_amount", precision: 12, scale: 2, null: false
    t.string "status", default: "active", null: false
    t.decimal "total_amount", precision: 12, scale: 2, null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["employee_request_id"], name: "index_advances_on_employee_request_id", unique: true
    t.index ["user_id", "status"], name: "index_advances_on_user_id_and_status"
    t.index ["user_id"], name: "index_advances_on_user_id"
  end

  create_table "api_access_tokens", force: :cascade do |t|
    t.bigint "api_session_id", null: false
    t.bigint "business_id", null: false
    t.string "token_digest", limit: 64, null: false
    t.integer "digest_version", limit: 2, default: 1, null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.index ["api_session_id"], name: "index_api_access_tokens_on_api_session_id"
    t.index ["business_id"], name: "index_api_access_tokens_on_business_id"
    t.index ["expires_at"], name: "index_api_access_tokens_on_expires_at"
    t.index ["token_digest"], name: "index_api_access_tokens_on_token_digest", unique: true
  end

  create_table "api_refresh_tokens", force: :cascade do |t|
    t.bigint "api_session_id", null: false
    t.bigint "business_id", null: false
    t.string "token_digest", limit: 64, null: false
    t.integer "digest_version", limit: 2, default: 1, null: false
    t.integer "generation", null: false
    t.datetime "expires_at", null: false
    t.datetime "used_at"
    t.bigint "replaced_by_id"
    t.text "replay_payload"
    t.datetime "created_at", null: false
    t.index ["api_session_id", "generation"], name: "index_api_refresh_tokens_on_api_session_id_and_generation", unique: true
    t.index ["business_id"], name: "index_api_refresh_tokens_on_business_id"
    t.index ["replaced_by_id"], name: "index_api_refresh_tokens_on_replaced_by_id"
    t.index ["token_digest"], name: "index_api_refresh_tokens_on_token_digest", unique: true
    t.index ["used_at"], name: "index_api_refresh_tokens_pending_replay_cleanup", where: "(replay_payload IS NOT NULL)"
  end

  create_table "api_sessions", force: :cascade do |t|
    t.uuid "public_id", null: false
    t.bigint "business_id", null: false
    t.bigint "user_id", null: false
    t.string "credential_fingerprint", null: false
    t.string "device_name", limit: 100
    t.string "device_platform", default: "other", null: false
    t.string "app_version", limit: 32
    t.string "client_install_digest"
    t.datetime "last_used_at"
    t.inet "last_used_ip"
    t.datetime "absolute_expires_at", null: false
    t.datetime "idle_expires_at", null: false
    t.datetime "revoked_at"
    t.string "revoked_reason"
    t.bigint "revoked_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "sign_in_method"
    t.string "transport", default: "bearer", null: false
    t.bigint "feature_generation"
    t.bigint "business_generation"
    t.bigint "user_generation"
    t.index ["business_id", "id"], name: "index_api_sessions_live_phone_by_business", where: "(((sign_in_method)::text = 'phone_otp'::text) AND (revoked_at IS NULL))"
    t.index ["business_id", "user_id"], name: "index_api_sessions_on_business_id_and_user_id"
    t.index ["public_id"], name: "index_api_sessions_on_public_id", unique: true
    t.index ["revoked_by_id"], name: "index_api_sessions_on_revoked_by_id"
    t.index ["user_id", "client_install_digest"], name: "index_api_sessions_one_live_per_install", unique: true, where: "((revoked_at IS NULL) AND (client_install_digest IS NOT NULL))"
    t.index ["user_id", "revoked_at"], name: "index_api_sessions_on_user_id_and_revoked_at"
    t.check_constraint "(revoked_at IS NULL) = (revoked_reason IS NULL)", name: "api_sessions_revocation_pair"
    t.check_constraint "COALESCE(feature_generation, 1::bigint) >= 1 AND COALESCE(business_generation, 1::bigint) >= 1 AND COALESCE(user_generation, 1::bigint) >= 1", name: "api_sessions_generations_positive"
    t.check_constraint "NOT sign_in_method::text IS DISTINCT FROM 'phone_otp'::text OR feature_generation IS NULL AND business_generation IS NULL AND user_generation IS NULL", name: "api_sessions_non_phone_generations_absent"
    t.check_constraint "device_platform::text = ANY (ARRAY['ios'::character varying, 'android'::character varying, 'web'::character varying, 'other'::character varying]::text[])", name: "api_sessions_device_platform_check"
    t.check_constraint "revoked_reason IS NULL OR (revoked_reason::text = ANY (ARRAY['logout'::character varying, 'logout_all'::character varying, 'admin_revoked'::character varying, 'refresh_reuse'::character varying, 'password_changed'::character varying, 'deactivated'::character varying, 'deleted'::character varying, 'session_limit'::character varying, 'replaced_by_login'::character varying, 'contact_changed'::character varying, 'business_deactivated'::character varying, 'feature_disabled'::character varying]::text[]))", name: "api_sessions_revoked_reason_check"
    t.check_constraint "sign_in_method IS NULL OR sign_in_method::text = 'phone_otp'::text", name: "api_sessions_sign_in_method_check"
    t.check_constraint "sign_in_method::text IS DISTINCT FROM 'phone_otp'::text OR feature_generation IS NOT NULL AND business_generation IS NOT NULL AND user_generation IS NOT NULL", name: "api_sessions_phone_generations_present"
    t.check_constraint "transport::text = 'bearer'::text OR NOT sign_in_method::text IS DISTINCT FROM 'phone_otp'::text", name: "api_sessions_cookie_is_phone_only"
    t.check_constraint "transport::text = ANY (ARRAY['bearer'::character varying, 'cookie'::character varying]::text[])", name: "api_sessions_transport_check"
  end

  create_table "attendance_adjustments", force: :cascade do |t|
    t.integer "adjusted_by_id", null: false
    t.integer "attendance_record_id", null: false
    t.datetime "created_at", null: false
    t.string "field_name", null: false
    t.text "new_value"
    t.text "old_value"
    t.text "reason", null: false
    t.index ["adjusted_by_id"], name: "index_attendance_adjustments_on_adjusted_by_id"
    t.index ["attendance_record_id", "created_at"], name: "idx_on_attendance_record_id_created_at_e057bc440f"
    t.index ["attendance_record_id"], name: "index_attendance_adjustments_on_attendance_record_id"
  end

  create_table "attendance_import_logs", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "imported_by_id", null: false
    t.string "filename", null: false
    t.string "status", default: "pending", null: false
    t.integer "total_rows", default: 0, null: false
    t.integer "imported_rows", default: 0, null: false
    t.integer "failed_rows_count", default: 0, null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id", "created_at"], name: "index_attendance_import_logs_on_business_id_and_created_at"
    t.index ["business_id"], name: "index_attendance_import_logs_on_business_id"
    t.index ["imported_by_id"], name: "index_attendance_import_logs_on_imported_by_id"
  end

  create_table "attendance_records", force: :cascade do |t|
    t.integer "branch_id"
    t.datetime "check_in_at", null: false
    t.decimal "check_in_latitude", precision: 10, scale: 8
    t.decimal "check_in_longitude", precision: 11, scale: 8
    t.datetime "check_out_at"
    t.decimal "check_out_latitude", precision: 10, scale: 8
    t.decimal "check_out_longitude", precision: 11, scale: 8
    t.datetime "created_at", null: false
    t.date "date", null: false
    t.integer "early_leave_minutes", default: 0, null: false
    t.integer "late_minutes", default: 0, null: false
    t.integer "shift_assignment_id"
    t.string "status", default: "incomplete", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.date "work_date", null: false
    t.integer "worked_minutes"
    t.string "check_in_source"
    t.string "check_out_source"
    t.integer "created_by_id"
    t.integer "updated_by_id"
    t.integer "overtime_minutes", default: 0, null: false
    t.datetime "deleted_at"
    t.bigint "deleted_by_id"
    t.text "deletion_notes"
    t.index ["branch_id", "date"], name: "index_attendance_records_on_branch_id_and_date"
    t.index ["branch_id"], name: "index_attendance_records_on_branch_id"
    t.index ["check_in_source"], name: "index_attendance_records_on_check_in_source"
    t.index ["created_by_id"], name: "index_attendance_records_on_created_by_id"
    t.index ["deleted_at"], name: "index_attendance_records_on_deleted_at"
    t.index ["shift_assignment_id"], name: "index_attendance_records_on_shift_assignment_id"
    t.index ["updated_by_id"], name: "index_attendance_records_on_updated_by_id"
    t.index ["user_id", "status"], name: "idx_att_records_user_status"
    t.index ["user_id", "status"], name: "index_attendance_records_on_user_id_and_status"
    t.index ["user_id", "work_date"], name: "idx_att_records_user_date"
    t.index ["user_id", "work_date"], name: "index_attendance_records_active_user_work_date", unique: true, where: "(deleted_at IS NULL)"
    t.index ["user_id"], name: "index_attendance_records_on_user_id"
  end

  create_table "audit_logs", force: :cascade do |t|
    t.bigint "actor_id", null: false
    t.bigint "business_id", null: false
    t.string "auditable_type", null: false
    t.bigint "auditable_id", null: false
    t.string "action", null: false
    t.jsonb "changes_json", default: {}, null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_audit_logs_on_actor_id"
    t.index ["auditable_type", "auditable_id"], name: "index_audit_logs_on_auditable"
    t.index ["business_id"], name: "index_audit_logs_on_business_id"
    t.index ["created_at"], name: "index_audit_logs_on_created_at"
  end

  create_table "balance_requests", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "created_by_id", null: false
    t.bigint "branch_id"
    t.bigint "approved_by_id"
    t.bigint "paid_by_id"
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.date "request_date", null: false
    t.text "notes", null: false
    t.string "status", default: "draft", null: false
    t.string "reference_number"
    t.text "rejection_reason"
    t.datetime "approved_at"
    t.datetime "paid_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "cancelled_by_id"
    t.datetime "cancelled_at"
    t.text "cancellation_reason"
    t.index ["approved_by_id"], name: "index_balance_requests_on_approved_by_id"
    t.index ["branch_id"], name: "index_balance_requests_on_branch_id"
    t.index ["business_id", "status"], name: "index_balance_requests_on_business_id_and_status"
    t.index ["business_id"], name: "index_balance_requests_on_business_id"
    t.index ["cancelled_by_id"], name: "index_balance_requests_on_cancelled_by_id"
    t.index ["created_by_id"], name: "index_balance_requests_on_created_by_id"
    t.index ["paid_by_id"], name: "index_balance_requests_on_paid_by_id"
    t.index ["reference_number"], name: "index_balance_requests_on_reference_number", unique: true, where: "(reference_number IS NOT NULL)"
  end

  create_table "bank_disputes", force: :cascade do |t|
    t.bigint "till_deposit_id"
    t.bigint "business_id", null: false
    t.bigint "branch_id", null: false
    t.bigint "opened_by_id", null: false
    t.string "status", default: "new", null: false
    t.date "transaction_date", null: false
    t.time "transaction_time"
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.string "bank_name", null: false
    t.string "terminal_id", null: false
    t.string "merchant_id"
    t.string "card_last4", limit: 4
    t.string "reference_number"
    t.string "stan"
    t.string "authorization_code"
    t.string "bank_ticket_number"
    t.datetime "opened_at", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "daily_reconciliation_id"
    t.string "kind", default: "missing_from_bank", null: false
    t.string "atm_location"
    t.index ["branch_id"], name: "index_bank_disputes_on_branch_id"
    t.index ["business_id"], name: "index_bank_disputes_on_business_id"
    t.index ["daily_reconciliation_id"], name: "index_bank_disputes_on_daily_reconciliation_id"
    t.index ["kind"], name: "index_bank_disputes_on_kind"
    t.index ["opened_by_id"], name: "index_bank_disputes_on_opened_by_id"
    t.index ["status"], name: "index_bank_disputes_on_status"
    t.index ["till_deposit_id", "status"], name: "index_bank_disputes_on_till_deposit_id_and_status"
    t.index ["till_deposit_id"], name: "index_bank_disputes_on_till_deposit_id"
  end

  create_table "bank_statement_transactions", force: :cascade do |t|
    t.bigint "bank_statement_id", null: false
    t.bigint "business_id", null: false
    t.date "transaction_date", null: false
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.string "reference_number"
    t.string "description"
    t.string "external_transaction_id"
    t.jsonb "raw_data", default: {}, null: false
    t.string "status", default: "pending", null: false
    t.string "match_method"
    t.text "match_notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "ignored_reason"
    t.string "transaction_type"
    t.integer "match_confidence"
    t.text "match_reason"
    t.index ["bank_statement_id"], name: "index_bank_statement_transactions_on_bank_statement_id"
    t.index ["business_id", "status"], name: "index_bank_statement_transactions_on_business_id_and_status"
    t.index ["business_id"], name: "index_bank_statement_transactions_on_business_id"
    t.index ["transaction_date"], name: "index_bank_statement_transactions_on_transaction_date"
  end

  create_table "bank_statements", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "branch_id"
    t.bigint "imported_by_id", null: false
    t.string "file_name", null: false
    t.date "statement_from", null: false
    t.date "statement_to", null: false
    t.string "status", default: "pending", null: false
    t.jsonb "column_mapping", default: {}, null: false
    t.integer "total_rows", default: 0, null: false
    t.integer "matched_rows", default: 0, null: false
    t.integer "unmatched_rows", default: 0, null: false
    t.integer "failed_rows", default: 0, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "deleted_at"
    t.bigint "deleted_by_id"
    t.text "deletion_notes"
    t.jsonb "preview_data", default: {}, null: false
    t.index ["branch_id"], name: "index_bank_statements_on_branch_id"
    t.index ["business_id", "branch_id"], name: "index_bank_statements_on_business_id_and_branch_id"
    t.index ["business_id", "statement_from", "statement_to"], name: "idx_bank_statements_on_business_date_range"
    t.index ["business_id", "status"], name: "index_bank_statements_on_business_id_and_status"
    t.index ["business_id"], name: "index_bank_statements_on_business_id"
    t.index ["deleted_at"], name: "index_bank_statements_on_deleted_at"
    t.index ["imported_by_id"], name: "index_bank_statements_on_imported_by_id"
  end

  create_table "biometric_devices", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.string "token", null: false
    t.string "location_note"
    t.boolean "active", default: true, null: false
    t.datetime "last_seen_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "branch_id"
    t.string "token_digest"
    t.index ["branch_id"], name: "index_biometric_devices_on_branch_id"
    t.index ["business_id", "name"], name: "index_biometric_devices_on_business_id_and_name", unique: true
    t.index ["business_id"], name: "index_biometric_devices_on_business_id"
    t.index ["token"], name: "index_biometric_devices_on_token", unique: true
    t.index ["token_digest"], name: "index_biometric_devices_on_token_digest", unique: true
  end

  create_table "biometric_punch_logs", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "biometric_device_id"
    t.bigint "employee_id"
    t.bigint "attendance_record_id"
    t.date "work_date"
    t.datetime "punched_at", null: false
    t.datetime "received_at", null: false
    t.string "action", null: false
    t.string "ip_address"
    t.text "raw_payload"
    t.text "error_message"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source", default: "biometric", null: false
    t.bigint "branch_id"
    t.index ["action"], name: "index_biometric_punch_logs_on_action"
    t.index ["attendance_record_id"], name: "index_biometric_punch_logs_on_attendance_record_id"
    t.index ["biometric_device_id"], name: "index_biometric_punch_logs_on_biometric_device_id"
    t.index ["branch_id"], name: "index_biometric_punch_logs_on_branch_id"
    t.index ["business_id"], name: "index_biometric_punch_logs_on_business_id"
    t.index ["employee_id", "punched_at"], name: "index_biometric_punch_logs_on_employee_id_and_punched_at"
    t.index ["employee_id"], name: "index_biometric_punch_logs_on_employee_id"
    t.index ["punched_at"], name: "index_biometric_punch_logs_on_punched_at"
    t.index ["received_at"], name: "index_biometric_punch_logs_on_received_at"
    t.index ["source"], name: "index_biometric_punch_logs_on_source"
  end

  create_table "branch_revenues", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "branch_id", null: false
    t.date "period_month", null: false
    t.decimal "amount", precision: 12, scale: 2, default: "0.0", null: false
    t.text "notes"
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id", "period_month"], name: "index_branch_revenues_on_branch_id_and_period_month", unique: true
    t.index ["branch_id"], name: "index_branch_revenues_on_branch_id"
    t.index ["business_id"], name: "index_branch_revenues_on_business_id"
    t.index ["created_by_id"], name: "index_branch_revenues_on_created_by_id"
  end

  create_table "branches", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.string "address"
    t.integer "business_id", null: false
    t.datetime "created_at", null: false
    t.boolean "geolocation_enabled", default: false, null: false
    t.decimal "latitude", precision: 10, scale: 8
    t.decimal "longitude", precision: 11, scale: 8
    t.string "name", null: false
    t.string "phone_number"
    t.integer "radius_meters", default: 100
    t.datetime "updated_at", null: false
    t.string "branch_type", default: "sales", null: false
    t.index ["branch_type"], name: "index_branches_on_branch_type"
    t.index ["business_id"], name: "index_branches_on_business_id"
    t.index ["id", "business_id"], name: "index_branches_on_id_and_business_id", unique: true
  end

  create_table "brands", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "business_id, lower((name)::text)", name: "index_brands_on_business_id_and_lower_name", unique: true
    t.index ["business_id"], name: "index_brands_on_business_id"
  end

  create_table "business_registration_links", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "branch_id"
    t.string "token_digest", null: false
    t.text "token", null: false
    t.bigint "created_by_id", null: false
    t.bigint "revoked_by_id"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id"], name: "index_business_registration_links_on_branch_id"
    t.index ["business_id"], name: "index_business_registration_links_on_business_id"
    t.index ["business_id"], name: "index_business_registration_links_one_active_per_business", unique: true, where: "((revoked_at IS NULL) AND (branch_id IS NULL))"
    t.index ["created_by_id"], name: "index_business_registration_links_on_created_by_id"
    t.index ["revoked_by_id"], name: "index_business_registration_links_on_revoked_by_id"
    t.index ["token_digest"], name: "index_business_registration_links_on_token_digest", unique: true
    t.check_constraint "(revoked_at IS NULL) = (revoked_by_id IS NULL)", name: "business_registration_links_revocation_pair"
  end

  create_table "businesses", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.integer "business_day_start_hour", default: 6, null: false
    t.datetime "created_at", null: false
    t.string "default_locale", default: "en", null: false
    t.string "name", null: false
    t.text "settings"
    t.string "timezone", default: "UTC", null: false
    t.datetime "updated_at", null: false
    t.integer "working_days_per_month", default: 26, null: false
    t.integer "max_late_permission_minutes"
    t.integer "max_early_leave_permission_minutes"
    t.bigint "owner_id"
    t.string "currency", default: "SAR", null: false
    t.decimal "max_salary_advance_percentage", precision: 5, scale: 2
    t.integer "overtime_grace_minutes", default: 0, null: false
    t.integer "payroll_auto_generate_day", comment: "day-of-month to auto-generate (nil = disabled, 1-28)"
    t.integer "payroll_cutoff_day", default: 0, null: false, comment: "attendance cutoff day for prior month (0 = end-of-month)"
    t.integer "employee_code_start", default: 1, null: false, comment: "starting number for auto-generated employee_code"
    t.boolean "variant_system_enabled", default: true, null: false
    t.string "barcode_prefix"
    t.integer "barcode_next_number", default: 1, null: false
    t.string "phone_country", limit: 2
    t.bigint "phone_session_generation", default: 1, null: false
    t.index ["owner_id"], name: "index_businesses_on_owner_id"
    t.check_constraint "phone_country IS NULL OR phone_country::text ~ '^[A-Z]{2}$'::text", name: "businesses_phone_country_format"
    t.check_constraint "phone_session_generation >= 1", name: "businesses_phone_session_generation_positive"
  end

  create_table "custody_accounts", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "user_id", null: false
    t.bigint "branch_id"
    t.string "name", null: false
    t.decimal "current_balance", precision: 12, scale: 2, default: "0.0", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id"], name: "index_custody_accounts_on_branch_id"
    t.index ["business_id", "user_id"], name: "index_custody_accounts_on_business_id_and_user_id", unique: true
    t.index ["business_id"], name: "index_custody_accounts_on_business_id"
    t.index ["user_id"], name: "index_custody_accounts_on_user_id"
  end

  create_table "custody_transactions", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "custody_account_id", null: false
    t.bigint "expense_id"
    t.bigint "transfer_counterparty_id"
    t.string "txn_type", null: false
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.text "notes"
    t.bigint "created_by_id"
    t.bigint "approved_by_id"
    t.datetime "approved_at"
    t.datetime "voided_at"
    t.bigint "voided_by_id"
    t.text "void_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source_type"
    t.bigint "source_id"
    t.bigint "financial_settlement_id"
    t.index ["approved_by_id"], name: "index_custody_transactions_on_approved_by_id"
    t.index ["business_id", "txn_type"], name: "index_custody_transactions_on_business_id_and_txn_type"
    t.index ["business_id"], name: "index_custody_transactions_on_business_id"
    t.index ["created_by_id"], name: "index_custody_transactions_on_created_by_id"
    t.index ["custody_account_id", "created_at"], name: "index_custody_transactions_on_account_and_created_at"
    t.index ["custody_account_id"], name: "index_custody_transactions_on_custody_account_id"
    t.index ["expense_id"], name: "index_custody_transactions_on_expense_id"
    t.index ["financial_settlement_id"], name: "index_custody_transactions_on_financial_settlement_id", unique: true
    t.index ["source_id"], name: "idx_custody_txn_one_active_shortage_settlement", unique: true, where: "(((txn_type)::text = 'shortage_settlement_deposit'::text) AND ((source_type)::text = 'RemainingDepositBalance'::text) AND (voided_at IS NULL))"
    t.index ["source_type", "source_id"], name: "index_custody_transactions_on_source"
    t.index ["transfer_counterparty_id"], name: "index_custody_transactions_on_transfer_counterparty_id"
    t.index ["voided_by_id"], name: "index_custody_transactions_on_voided_by_id"
  end

  create_table "daily_reconciliations", force: :cascade do |t|
    t.bigint "verified_by_id"
    t.datetime "verified_at"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "branch_id", null: false
    t.bigint "business_id", null: false
    t.date "business_date"
    t.string "state", default: "open", null: false
    t.datetime "opened_at", null: false
    t.datetime "closed_at"
    t.datetime "deposited_at"
    t.bigint "opening_float_source_handover_id"
    t.jsonb "opening_float_override_amounts"
    t.index ["branch_id", "business_date"], name: "idx_dr_unique_branch_business_date", unique: true, where: "(business_date IS NOT NULL)"
    t.index ["branch_id"], name: "idx_dr_one_open_per_branch", unique: true, where: "((state)::text = 'open'::text)"
    t.index ["branch_id"], name: "idx_dr_one_waiting_per_branch", unique: true, where: "((state)::text = 'waiting_for_opening'::text)"
    t.index ["branch_id"], name: "index_dr_on_branch_id"
    t.index ["business_id", "opened_at"], name: "index_dr_on_business_id_and_opened_at"
    t.index ["business_id"], name: "index_dr_on_business_id"
    t.index ["opening_float_source_handover_id"], name: "index_dr_on_opening_float_source_handover_id"
    t.index ["verified_by_id"], name: "index_daily_reconciliations_on_verified_by_id"
  end

  create_table "departments", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "business_id, lower((name)::text)", name: "index_departments_on_business_id_and_lower_name", unique: true
    t.index ["business_id"], name: "index_departments_on_business_id"
  end

  create_table "deposit_matches", force: :cascade do |t|
    t.bigint "till_deposit_id", null: false
    t.bigint "bank_statement_transaction_id", null: false
    t.decimal "matched_amount", precision: 12, scale: 2, null: false
    t.bigint "matched_by_id"
    t.datetime "matched_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["bank_statement_transaction_id"], name: "index_deposit_matches_on_bank_statement_transaction_id"
    t.index ["bank_statement_transaction_id"], name: "index_deposit_matches_on_transaction_unique", unique: true
    t.index ["matched_by_id"], name: "index_deposit_matches_on_matched_by_id"
    t.index ["till_deposit_id"], name: "index_deposit_matches_on_till_deposit_id"
  end

  create_table "deposit_responsibility_transfers", force: :cascade do |t|
    t.bigint "daily_reconciliation_id", null: false
    t.bigint "from_user_id", null: false
    t.bigint "to_user_id", null: false
    t.datetime "accepted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "cancelled_at"
    t.bigint "cancelled_by_id"
    t.bigint "initiated_by_id"
    t.bigint "accepted_by_id"
    t.bigint "rejected_by_id"
    t.datetime "rejected_at"
    t.text "rejection_reason"
    t.text "notes"
    t.index ["accepted_by_id"], name: "index_deposit_responsibility_transfers_on_accepted_by_id"
    t.index ["cancelled_by_id"], name: "index_deposit_responsibility_transfers_on_cancelled_by_id"
    t.index ["daily_reconciliation_id"], name: "idx_drt_one_pending_per_dr", unique: true, where: "((accepted_at IS NULL) AND (cancelled_at IS NULL) AND (rejected_at IS NULL))"
    t.index ["daily_reconciliation_id"], name: "idx_on_daily_reconciliation_id_5e4449e75b"
    t.index ["from_user_id"], name: "index_deposit_responsibility_transfers_on_from_user_id"
    t.index ["initiated_by_id"], name: "index_deposit_responsibility_transfers_on_initiated_by_id"
    t.index ["rejected_by_id"], name: "index_deposit_responsibility_transfers_on_rejected_by_id"
    t.index ["to_user_id"], name: "index_deposit_responsibility_transfers_on_to_user_id"
  end

  create_table "durable_audit_receipts", force: :cascade do |t|
    t.uuid "entry_key", null: false
    t.bigint "audit_log_id", null: false
    t.datetime "created_at", null: false
    t.index ["audit_log_id"], name: "index_durable_audit_receipts_on_audit_log_id", unique: true
    t.index ["entry_key", "audit_log_id"], name: "index_durable_audit_receipts_on_entry_key_and_audit_log", unique: true
    t.index ["entry_key"], name: "index_durable_audit_receipts_on_entry_key", unique: true
  end

  create_table "employee_attendance_requirements", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "user_id", null: false
    t.string "status", null: false
    t.date "effective_from", null: false
    t.string "source", null: false
    t.string "effective_date_basis"
    t.text "reason"
    t.bigint "changed_by_id", null: false
    t.datetime "created_at", null: false
    t.index ["business_id"], name: "index_employee_attendance_requirements_on_business_id"
    t.index ["changed_by_id"], name: "index_employee_attendance_requirements_on_changed_by_id"
    t.index ["user_id", "effective_from", "id"], name: "index_employee_attendance_requirements_on_user_timeline"
    t.check_constraint "source::text = 'backfill'::text OR effective_date_basis IS NULL", name: "employee_attendance_requirements_basis_backfill_only"
    t.check_constraint "source::text = ANY (ARRAY['creation'::character varying::text, 'hr_change'::character varying::text, 'backfill'::character varying::text])", name: "employee_attendance_requirements_source"
    t.check_constraint "status::text <> 'not_reviewed'::text OR source::text = 'backfill'::text", name: "employee_attendance_requirements_not_reviewed_backfill_only"
    t.check_constraint "status::text = ANY (ARRAY['required'::character varying::text, 'not_required'::character varying::text, 'not_reviewed'::character varying::text])", name: "employee_attendance_requirements_status"
  end

  create_table "employee_data_request_events", force: :cascade do |t|
    t.bigint "employee_data_request_id", null: false
    t.bigint "actor_id", null: false
    t.bigint "revision_id"
    t.string "action", null: false
    t.text "note"
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_employee_data_request_events_on_actor_id"
    t.index ["employee_data_request_id"], name: "index_employee_data_request_events_on_employee_data_request_id"
    t.index ["revision_id"], name: "index_employee_data_request_events_on_revision_id"
  end

  create_table "employee_data_request_revisions", force: :cascade do |t|
    t.bigint "employee_data_request_id", null: false
    t.integer "revision_number", null: false
    t.bigint "submitted_by_id", null: false
    t.string "full_name", null: false
    t.string "national_id", null: false
    t.string "phone_number", null: false
    t.text "address"
    t.date "date_of_birth", null: false
    t.text "manager_notes"
    t.datetime "created_at", null: false
    t.date "identity_card_expiry_date"
    t.string "job_title"
    t.date "hire_date"
    t.string "emergency_contact_name"
    t.string "emergency_contact_phone"
    t.string "emergency_contact_relationship"
    t.string "source", default: "submission", null: false
    t.index ["employee_data_request_id", "revision_number"], name: "index_edr_revisions_on_request_and_number", unique: true
    t.index ["employee_data_request_id"], name: "idx_on_employee_data_request_id_86bca1c4fa"
    t.index ["national_id"], name: "index_employee_data_request_revisions_on_national_id"
    t.index ["submitted_by_id"], name: "index_employee_data_request_revisions_on_submitted_by_id"
  end

  create_table "employee_data_requests", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "submitted_by_id", null: false
    t.string "status", default: "pending_review", null: false
    t.bigint "reviewed_by_id"
    t.datetime "reviewed_at"
    t.bigint "employee_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id", "status"], name: "index_employee_data_requests_on_business_id_and_status"
    t.index ["business_id"], name: "index_employee_data_requests_on_business_id"
    t.index ["employee_id"], name: "index_employee_data_requests_on_employee_id"
    t.index ["reviewed_by_id"], name: "index_employee_data_requests_on_reviewed_by_id"
    t.index ["submitted_by_id"], name: "index_employee_data_requests_on_submitted_by_id"
  end

  create_table "employee_insurance_profiles", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "user_id", null: false
    t.bigint "created_by_id", null: false
    t.boolean "insured", default: false, null: false
    t.decimal "employee_contribution_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "employer_contribution_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.date "insurance_start_date"
    t.date "insurance_end_date"
    t.string "insurance_number"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id"], name: "index_employee_insurance_profiles_on_business_id"
    t.index ["created_by_id"], name: "index_employee_insurance_profiles_on_created_by_id"
    t.index ["user_id"], name: "index_employee_insurance_profiles_on_user_id", unique: true
  end

  create_table "employee_obligations", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "business_id", null: false
    t.bigint "created_by_id", null: false
    t.string "obligation_type", null: false
    t.string "title", null: false
    t.text "description"
    t.text "notes"
    t.decimal "total_amount", precision: 12, scale: 2, null: false
    t.decimal "remaining_amount", precision: 12, scale: 2, null: false
    t.decimal "installment_amount", precision: 12, scale: 2, null: false
    t.integer "start_month", null: false
    t.integer "start_year", null: false
    t.integer "end_month"
    t.integer "end_year"
    t.string "status", default: "active", null: false
    t.boolean "auto_deduct", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "installments_count", default: 1, null: false
    t.index ["business_id", "status"], name: "index_employee_obligations_on_business_id_and_status"
    t.index ["business_id"], name: "index_employee_obligations_on_business_id"
    t.index ["created_by_id"], name: "index_employee_obligations_on_created_by_id"
    t.index ["user_id", "status"], name: "index_employee_obligations_on_user_id_and_status"
    t.index ["user_id"], name: "index_employee_obligations_on_user_id"
  end

  create_table "employee_reconciliation_summaries", force: :cascade do |t|
    t.bigint "daily_reconciliation_id", null: false
    t.bigint "user_id", null: false
    t.datetime "computed_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["daily_reconciliation_id", "user_id"], name: "idx_emp_recon_summaries_unique_per_dr_user", unique: true
    t.index ["daily_reconciliation_id"], name: "idx_on_daily_reconciliation_id_e999f303be"
    t.index ["user_id"], name: "index_employee_reconciliation_summaries_on_user_id"
  end

  create_table "employee_reconciliation_summary_amounts", force: :cascade do |t|
    t.bigint "employee_reconciliation_summary_id", null: false
    t.bigint "payment_method_id", null: false
    t.string "payment_method_name", null: false
    t.decimal "collected_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "refund_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["employee_reconciliation_summary_id", "payment_method_id"], name: "idx_emp_recon_amounts_unique_per_summary_pm", unique: true
    t.index ["employee_reconciliation_summary_id"], name: "idx_on_employee_reconciliation_summary_id_f8938bb653"
    t.index ["payment_method_id"], name: "idx_on_payment_method_id_f81f5cca62"
  end

  create_table "employee_requests", force: :cascade do |t|
    t.boolean "affects_payroll", default: false, null: false
    t.decimal "amount", precision: 12, scale: 2
    t.datetime "created_at", null: false
    t.text "reason", null: false
    t.string "request_type", null: false
    t.date "requested_for_date", null: false
    t.text "response_note"
    t.datetime "reviewed_at"
    t.integer "reviewed_by_id"
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.integer "duration_minutes"
    t.string "correction_type"
    t.string "proposed_time"
    t.string "approved_time"
    t.datetime "original_check_in_at"
    t.datetime "original_check_out_at"
    t.date "proposed_date"
    t.bigint "cancelled_by_id"
    t.datetime "cancelled_at"
    t.text "cancellation_reason"
    t.string "original_check_in_source"
    t.string "original_check_out_source"
    t.datetime "approved_punch_at"
    t.bigint "submitted_by_id"
    t.string "requested_check_in_time"
    t.string "requested_check_out_time"
    t.boolean "submitted_record_found"
    t.bigint "submitted_attendance_record_id"
    t.datetime "submitted_check_in_at"
    t.datetime "submitted_check_out_at"
    t.datetime "approved_check_in_at"
    t.datetime "approved_check_out_at"
    t.bigint "attendance_record_id"
    t.index ["cancelled_by_id"], name: "index_employee_requests_on_cancelled_by_id"
    t.index ["reviewed_by_id"], name: "index_employee_requests_on_reviewed_by_id"
    t.index ["submitted_by_id"], name: "index_employee_requests_on_submitted_by_id"
    t.index ["user_id", "request_type", "requested_for_date"], name: "idx_on_user_id_request_type_requested_for_date_bed206bfdf"
    t.index ["user_id"], name: "index_employee_requests_on_user_id"
  end

  create_table "evaluation_criteria", force: :cascade do |t|
    t.bigint "evaluation_template_id", null: false
    t.string "name", null: false
    t.text "description"
    t.integer "sort_order", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["evaluation_template_id", "sort_order"], name: "idx_on_evaluation_template_id_sort_order_1f1b8b8ce2"
    t.index ["evaluation_template_id"], name: "index_evaluation_criteria_on_evaluation_template_id"
  end

  create_table "evaluation_templates", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "department_id", null: false
    t.string "name", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id"], name: "index_evaluation_templates_on_business_id"
    t.index ["department_id", "active"], name: "index_evaluation_templates_on_department_id_and_active"
    t.index ["department_id"], name: "index_evaluation_templates_on_department_id"
  end

  create_table "expense_allocations", force: :cascade do |t|
    t.bigint "expense_id", null: false
    t.bigint "branch_id", null: false
    t.decimal "allocation_percentage", precision: 5, scale: 2, default: "0.0", null: false
    t.decimal "allocated_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id"], name: "index_expense_allocations_on_branch_id"
    t.index ["expense_id", "branch_id"], name: "index_expense_allocations_on_expense_id_and_branch_id", unique: true
    t.index ["expense_id"], name: "index_expense_allocations_on_expense_id"
  end

  create_table "expense_categories", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.text "description"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "business_id, lower((name)::text)", name: "index_expense_categories_on_business_id_and_lower_name", unique: true
    t.index ["business_id"], name: "index_expense_categories_on_business_id"
  end

  create_table "expense_taggings", force: :cascade do |t|
    t.bigint "expense_id", null: false
    t.bigint "expense_tag_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expense_id", "expense_tag_id"], name: "index_expense_taggings_on_expense_id_and_expense_tag_id", unique: true
    t.index ["expense_id"], name: "index_expense_taggings_on_expense_id"
    t.index ["expense_tag_id"], name: "index_expense_taggings_on_expense_tag_id"
  end

  create_table "expense_tags", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "business_id, lower((name)::text)", name: "index_expense_tags_on_business_id_and_lower_name", unique: true
    t.index ["business_id"], name: "index_expense_tags_on_business_id"
  end

  create_table "expense_types", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "expense_category_id", null: false
    t.string "name", null: false
    t.text "description"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "expense_category_id, lower((name)::text)", name: "index_expense_types_on_category_id_and_lower_name", unique: true
    t.index ["business_id"], name: "index_expense_types_on_business_id"
    t.index ["expense_category_id"], name: "index_expense_types_on_expense_category_id"
  end

  create_table "expenses", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "branch_id"
    t.bigint "expense_category_id", null: false
    t.bigint "expense_type_id"
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.date "expense_date", null: false
    t.text "description"
    t.string "reference_number", null: false
    t.string "status", default: "draft", null: false
    t.text "notes"
    t.boolean "is_shared", default: false, null: false
    t.bigint "created_by_id"
    t.bigint "approved_by_id"
    t.datetime "approved_at"
    t.datetime "rejected_at"
    t.text "rejection_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "source_recurring_expense_id"
    t.boolean "deduct_from_balance", default: false, null: false
    t.string "distribution_method"
    t.string "payment_source", default: "unpaid", null: false
    t.bigint "source_pos_import_id"
    t.datetime "voided_at"
    t.bigint "voided_by_id"
    t.text "void_reason"
    t.bigint "source_payroll_period_id"
    t.datetime "cancelled_at"
    t.bigint "cancelled_by_id"
    t.text "cancellation_reason"
    t.string "payment_type", default: "direct", null: false
    t.boolean "unallocated", default: false, null: false
    t.index ["approved_by_id"], name: "index_expenses_on_approved_by_id"
    t.index ["branch_id", "expense_date"], name: "index_expenses_on_branch_id_and_expense_date"
    t.index ["business_id", "expense_date"], name: "index_expenses_on_business_id_and_expense_date"
    t.index ["business_id", "reference_number"], name: "index_expenses_on_business_id_and_reference_number", unique: true
    t.index ["business_id", "status"], name: "index_expenses_on_business_id_and_status"
    t.index ["business_id"], name: "index_expenses_on_business_id"
    t.index ["cancelled_by_id"], name: "index_expenses_on_cancelled_by_id"
    t.index ["created_by_id"], name: "index_expenses_on_created_by_id"
    t.index ["expense_category_id"], name: "index_expenses_on_expense_category_id"
    t.index ["expense_type_id"], name: "index_expenses_on_expense_type_id"
    t.index ["source_payroll_period_id", "unallocated"], name: "idx_expenses_on_active_source_payroll_period", unique: true, where: "((source_payroll_period_id IS NOT NULL) AND (voided_at IS NULL))"
    t.index ["source_pos_import_id", "branch_id"], name: "idx_expenses_on_source_pos_import_and_branch", unique: true, where: "(source_pos_import_id IS NOT NULL)"
    t.index ["source_recurring_expense_id", "expense_date"], name: "index_expenses_on_recurring_source_and_date", unique: true, where: "(source_recurring_expense_id IS NOT NULL)"
    t.index ["source_recurring_expense_id"], name: "index_expenses_on_source_recurring_expense_id"
    t.index ["voided_by_id"], name: "index_expenses_on_voided_by_id"
    t.check_constraint "NOT unallocated OR branch_id IS NULL AND is_shared = false AND source_payroll_period_id IS NOT NULL", name: "expenses_unallocated_payroll_only"
  end

  create_table "external_identities", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "user_id", null: false
    t.string "provider", null: false
    t.string "subject", limit: 255, null: false
    t.string "email"
    t.datetime "linked_at", null: false
    t.datetime "last_sign_in_at"
    t.datetime "unlinked_at"
    t.bigint "unlinked_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id"], name: "index_external_identities_on_business_id"
    t.index ["provider", "subject"], name: "index_external_identities_one_live_per_subject", unique: true, where: "(unlinked_at IS NULL)"
    t.index ["unlinked_by_id"], name: "index_external_identities_on_unlinked_by_id"
    t.index ["user_id", "business_id"], name: "index_external_identities_on_user_and_business"
    t.index ["user_id", "provider"], name: "index_external_identities_one_live_per_user", unique: true, where: "(unlinked_at IS NULL)"
    t.check_constraint "provider::text = 'google'::text", name: "external_identities_provider_check"
    t.check_constraint "subject::text <> ''::text", name: "external_identities_subject_present"
    t.check_constraint "unlinked_by_id IS NULL OR unlinked_at IS NOT NULL", name: "external_identities_unlink_pair"
  end

  create_table "external_identity_nonces", force: :cascade do |t|
    t.string "nonce_digest", limit: 64, null: false
    t.string "purpose", null: false
    t.string "user_binding", limit: 64
    t.datetime "expires_at", null: false
    t.datetime "consumed_at"
    t.datetime "created_at", null: false
    t.index ["expires_at"], name: "index_external_identity_nonces_on_expires_at"
    t.index ["nonce_digest"], name: "index_external_identity_nonces_on_nonce_digest", unique: true
    t.check_constraint "(purpose::text = 'link'::text) = (user_binding IS NOT NULL)", name: "external_identity_nonces_link_binding"
    t.check_constraint "purpose::text = ANY (ARRAY['sign_in'::character varying, 'link'::character varying]::text[])", name: "external_identity_nonces_purpose_check"
  end

  create_table "financial_adjustments", force: :cascade do |t|
    t.string "adjustable_type", null: false
    t.bigint "adjustable_id", null: false
    t.bigint "business_id", null: false
    t.bigint "actor_id", null: false
    t.bigint "approved_by_id"
    t.datetime "approved_at"
    t.string "reason_code", null: false
    t.text "notes", null: false
    t.jsonb "before_data", default: {}, null: false
    t.jsonb "after_data", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_financial_adjustments_on_actor_id"
    t.index ["adjustable_type", "adjustable_id"], name: "index_financial_adjustments_on_adjustable"
    t.index ["approved_by_id"], name: "index_financial_adjustments_on_approved_by_id"
    t.index ["business_id"], name: "index_financial_adjustments_on_business_id"
    t.index ["created_at"], name: "index_financial_adjustments_on_created_at"
    t.index ["reason_code"], name: "index_financial_adjustments_on_reason_code"
  end

  create_table "financial_settlements", force: :cascade do |t|
    t.string "settleable_type", null: false
    t.bigint "settleable_id", null: false
    t.string "funding_source_type"
    t.bigint "funding_source_id"
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.datetime "settled_at", null: false
    t.bigint "created_by_id"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source_kind"
    t.string "reference"
    t.bigint "reverses_settlement_id"
    t.index ["created_by_id"], name: "index_financial_settlements_on_created_by_id"
    t.index ["funding_source_type", "funding_source_id"], name: "index_financial_settlements_on_funding_source"
    t.index ["reverses_settlement_id"], name: "index_financial_settlements_on_reverses_settlement_id", unique: true
    t.index ["settleable_type", "settleable_id"], name: "index_financial_settlements_on_settleable"
  end

  create_table "goods_receipt_items", force: :cascade do |t|
    t.bigint "goods_receipt_id", null: false
    t.bigint "product_id", null: false
    t.decimal "quantity", precision: 12, scale: 3, null: false
    t.decimal "unit_cost", precision: 16, scale: 8, null: false
    t.decimal "total_cost", precision: 14, scale: 4, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "purchase_request_item_id"
    t.decimal "entered_quantity", precision: 12, scale: 3
    t.bigint "packaging_level_id"
    t.decimal "entered_unit_cost", precision: 16, scale: 8
    t.string "unit_of_measure"
    t.index ["goods_receipt_id"], name: "index_goods_receipt_items_on_goods_receipt_id"
    t.index ["packaging_level_id"], name: "index_goods_receipt_items_on_packaging_level_id"
    t.index ["product_id"], name: "index_goods_receipt_items_on_product_id"
    t.index ["purchase_request_item_id"], name: "index_goods_receipt_items_on_purchase_request_item_id"
    t.check_constraint "entered_quantity IS NULL OR entered_quantity > 0::numeric", name: "goods_receipt_items_entered_quantity_positive"
  end

  create_table "goods_receipts", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "warehouse_id", null: false
    t.bigint "supplier_id"
    t.bigint "created_by_id"
    t.string "receipt_number", null: false
    t.date "received_on", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "voided_at"
    t.bigint "voided_by_id"
    t.text "void_reason"
    t.string "status", default: "draft", null: false
    t.string "funding_source_kind", default: "supplier_credit", null: false
    t.string "funding_source_type"
    t.bigint "funding_source_id"
    t.datetime "confirmed_at"
    t.bigint "confirmed_by_id"
    t.string "approval_status", default: "draft", null: false
    t.bigint "decided_by_id"
    t.datetime "decided_at"
    t.text "rejection_reason"
    t.bigint "purchase_request_id"
    t.index ["business_id", "receipt_number"], name: "index_goods_receipts_on_business_id_and_receipt_number", unique: true
    t.index ["business_id"], name: "index_goods_receipts_on_business_id"
    t.index ["confirmed_by_id"], name: "index_goods_receipts_on_confirmed_by_id"
    t.index ["created_by_id"], name: "index_goods_receipts_on_created_by_id"
    t.index ["decided_by_id"], name: "index_goods_receipts_on_decided_by_id"
    t.index ["funding_source_type", "funding_source_id"], name: "index_goods_receipts_on_funding_source"
    t.index ["purchase_request_id"], name: "index_goods_receipts_on_purchase_request_id"
    t.index ["supplier_id"], name: "index_goods_receipts_on_supplier_id"
    t.index ["voided_by_id"], name: "index_goods_receipts_on_voided_by_id"
    t.index ["warehouse_id"], name: "index_goods_receipts_on_warehouse_id"
  end

  create_table "holidays", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.date "date", null: false
    t.string "name", null: false
    t.string "kind", null: false
    t.bigint "created_by_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id", "date"], name: "index_holidays_on_business_id_and_date", unique: true
    t.index ["created_by_id"], name: "index_holidays_on_created_by_id"
    t.check_constraint "kind::text = ANY (ARRAY['public'::character varying::text, 'company'::character varying::text])", name: "holidays_kind_known"
  end

  create_table "inventory_access_scope_branches", force: :cascade do |t|
    t.bigint "inventory_access_scope_id", null: false
    t.bigint "branch_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id"], name: "index_inventory_access_scope_branches_on_branch_id"
    t.index ["inventory_access_scope_id", "branch_id"], name: "index_inventory_access_scope_branches_unique", unique: true
  end

  create_table "inventory_access_scopes", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "user_id", null: false
    t.string "scope_type", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id"], name: "index_inventory_access_scopes_on_business_id"
    t.index ["user_id"], name: "index_inventory_access_scopes_on_user_id", unique: true
    t.check_constraint "scope_type::text = ANY (ARRAY['current_shift_branch'::character varying::text, 'assigned_branches'::character varying::text, 'selected_warehouses'::character varying::text, 'all_sales_branches'::character varying::text])", name: "inventory_access_scopes_scope_type_valid"
  end

  create_table "inventory_average_cost_changes", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "product_id", null: false
    t.decimal "previous_average_cost", precision: 16, scale: 8, null: false
    t.decimal "new_average_cost", precision: 16, scale: 8, null: false
    t.decimal "on_hand_before", precision: 14, scale: 3
    t.decimal "quantity", precision: 14, scale: 3
    t.decimal "unit_cost", precision: 16, scale: 8
    t.string "trigger", null: false
    t.string "source_type"
    t.bigint "source_id"
    t.bigint "inventory_movement_id"
    t.string "operation_ref"
    t.bigint "actor_id"
    t.boolean "system", default: false, null: false
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_inventory_average_cost_changes_on_actor_id"
    t.index ["business_id"], name: "index_inventory_average_cost_changes_on_business_id"
    t.index ["inventory_movement_id"], name: "index_inventory_average_cost_changes_on_inventory_movement_id"
    t.index ["operation_ref"], name: "index_inventory_average_cost_changes_on_operation_ref"
    t.index ["product_id"], name: "index_inventory_average_cost_changes_on_product_id"
    t.index ["source_type", "source_id"], name: "index_inventory_average_cost_changes_on_source"
    t.check_constraint "actor_id IS NOT NULL OR system", name: "inventory_average_cost_changes_actor_or_system"
    t.check_constraint "trigger::text = ANY (ARRAY['receipt_posted'::character varying::text, 'opening_balance_posted'::character varying::text, 'document_voided'::character varying::text, 'manual_recalculation'::character varying::text, 'batch_replay'::character varying::text, 'unit_conversion'::character varying::text])", name: "inventory_average_cost_changes_trigger_check"
  end

  create_table "inventory_movements", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "product_id", null: false
    t.bigint "warehouse_id", null: false
    t.string "direction", null: false
    t.string "reason", null: false
    t.decimal "quantity", precision: 12, scale: 3, null: false
    t.decimal "unit_cost", precision: 16, scale: 8, default: "0.0", null: false
    t.string "source_type"
    t.bigint "source_id"
    t.date "occurred_on", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "branch_id"
    t.string "unit_of_measure"
    t.index ["branch_id", "occurred_on"], name: "index_inventory_movements_on_branch_id_and_occurred_on"
    t.index ["business_id", "occurred_on"], name: "index_inventory_movements_on_business_id_and_occurred_on"
    t.index ["business_id"], name: "index_inventory_movements_on_business_id"
    t.index ["product_id", "warehouse_id"], name: "index_inventory_movements_on_product_id_and_warehouse_id"
    t.index ["product_id"], name: "index_inventory_movements_on_product_id"
    t.index ["source_type", "source_id"], name: "index_inventory_movements_on_source"
    t.index ["warehouse_id"], name: "index_inventory_movements_on_warehouse_id"
  end

  create_table "inventory_packaging_entries", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "product_id", null: false
    t.bigint "warehouse_id", null: false
    t.bigint "packaging_level_id", null: false
    t.integer "package_delta", null: false
    t.string "kind", null: false
    t.bigint "inventory_movement_id"
    t.string "source_type"
    t.bigint "source_id"
    t.date "occurred_on", null: false
    t.datetime "created_at", null: false
    t.index ["business_id"], name: "index_inventory_packaging_entries_on_business_id"
    t.index ["inventory_movement_id"], name: "index_inventory_packaging_entries_on_inventory_movement_id"
    t.index ["product_id", "warehouse_id", "packaging_level_id"], name: "index_inventory_packaging_entries_balance"
    t.index ["source_type", "source_id"], name: "index_inventory_packaging_entries_on_source"
    t.check_constraint "kind::text = ANY (ARRAY['moved'::character varying::text, 'breakdown'::character varying::text, 'count_correction'::character varying::text, 'conversion'::character varying::text])", name: "inventory_packaging_entries_kind_check"
    t.check_constraint "package_delta <> 0", name: "inventory_packaging_entries_delta_nonzero"
  end

  create_table "inventory_unit_conversion_lines", force: :cascade do |t|
    t.bigint "inventory_unit_conversion_id", null: false
    t.bigint "warehouse_id", null: false
    t.decimal "quantity_before", precision: 14, scale: 3, null: false
    t.decimal "quantity_after", precision: 14, scale: 3, null: false
    t.jsonb "packages", default: {}, null: false
    t.bigint "out_movement_id"
    t.bigint "in_movement_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["in_movement_id"], name: "index_inventory_unit_conversion_lines_on_in_movement_id"
    t.index ["inventory_unit_conversion_id", "warehouse_id"], name: "index_unit_conversion_lines_on_conversion_and_warehouse", unique: true
    t.index ["inventory_unit_conversion_id"], name: "idx_on_inventory_unit_conversion_id_d12e5de889"
    t.index ["out_movement_id"], name: "index_inventory_unit_conversion_lines_on_out_movement_id"
    t.index ["warehouse_id"], name: "index_inventory_unit_conversion_lines_on_warehouse_id"
  end

  create_table "inventory_unit_conversions", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "product_id", null: false
    t.string "conversion_number", null: false
    t.string "from_unit", null: false
    t.string "to_unit", null: false
    t.decimal "factor", precision: 20, scale: 10, null: false
    t.text "reason", null: false
    t.string "status", default: "posted", null: false
    t.decimal "stock_before", precision: 14, scale: 3, default: "0.0", null: false
    t.decimal "stock_after", precision: 14, scale: 3, default: "0.0", null: false
    t.decimal "value_before", precision: 16, scale: 4, default: "0.0", null: false
    t.decimal "value_after", precision: 16, scale: 4, default: "0.0", null: false
    t.decimal "previous_average_cost", precision: 16, scale: 8, null: false
    t.decimal "new_average_cost", precision: 16, scale: 8, null: false
    t.decimal "previous_last_purchase_price", precision: 16, scale: 8
    t.decimal "new_last_purchase_price", precision: 16, scale: 8
    t.decimal "previous_measure_amount", precision: 12, scale: 3
    t.decimal "new_measure_amount", precision: 12, scale: 3
    t.datetime "previous_unit_converted_at"
    t.bigint "movements_before_id"
    t.bigint "movements_after_id"
    t.jsonb "packaging_snapshot", default: {}, null: false
    t.jsonb "thresholds_snapshot", default: {}, null: false
    t.bigint "posted_by_id", null: false
    t.datetime "posted_at", null: false
    t.bigint "voided_by_id"
    t.datetime "voided_at"
    t.text "void_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id", "conversion_number"], name: "idx_on_business_id_conversion_number_307901ba45", unique: true
    t.index ["business_id"], name: "index_inventory_unit_conversions_on_business_id"
    t.index ["posted_by_id"], name: "index_inventory_unit_conversions_on_posted_by_id"
    t.index ["product_id"], name: "index_inventory_unit_conversions_on_product_id"
    t.index ["voided_by_id"], name: "index_inventory_unit_conversions_on_voided_by_id"
    t.check_constraint "(status::text = 'voided'::text) = (voided_at IS NOT NULL)", name: "inventory_unit_conversions_voided_at"
    t.check_constraint "factor > 0::numeric", name: "inventory_unit_conversions_factor_positive"
    t.check_constraint "from_unit::text <> to_unit::text", name: "inventory_unit_conversions_units_differ"
    t.check_constraint "length(btrim(reason)) > 0", name: "inventory_unit_conversions_reason_present"
    t.check_constraint "status::text = ANY (ARRAY['posted'::character varying::text, 'voided'::character varying::text])", name: "inventory_unit_conversions_status_check"
  end

  create_table "job_titles", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "business_id, lower((name)::text)", name: "index_job_titles_on_business_id_and_lower_name", unique: true
    t.index ["business_id"], name: "index_job_titles_on_business_id"
  end

  create_table "laundry_batch_consumptions", force: :cascade do |t|
    t.bigint "laundry_batch_id"
    t.bigint "product_id", null: false
    t.bigint "inventory_movement_id", null: false
    t.decimal "quantity", precision: 12, scale: 3, null: false
    t.decimal "unit_cost_snapshot", precision: 16, scale: 8, default: "0.0", null: false
    t.decimal "total_cost_snapshot", precision: 14, scale: 4, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "laundry_branch_id"
    t.index ["inventory_movement_id"], name: "index_laundry_batch_consumptions_on_inventory_movement_id"
    t.index ["laundry_batch_id"], name: "index_laundry_batch_consumptions_on_laundry_batch_id"
    t.index ["laundry_branch_id"], name: "index_laundry_batch_consumptions_on_laundry_branch_id"
    t.index ["product_id"], name: "index_laundry_batch_consumptions_on_product_id"
  end

  create_table "laundry_batches", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "laundry_branch_id", null: false
    t.bigint "towel_type_id", null: false
    t.string "batch_number", null: false
    t.string "status", default: "draft", null: false
    t.decimal "input_quantity", precision: 12, scale: 3, default: "0.0", null: false
    t.decimal "output_clean_quantity", precision: 12, scale: 3, default: "0.0", null: false
    t.decimal "damaged_quantity", precision: 12, scale: 3, default: "0.0", null: false
    t.decimal "disposed_quantity", precision: 12, scale: 3, default: "0.0", null: false
    t.bigint "operator_id"
    t.bigint "created_by_id"
    t.bigint "completed_by_id"
    t.datetime "started_at"
    t.datetime "completed_at"
    t.text "notes"
    t.datetime "voided_at"
    t.bigint "voided_by_id"
    t.text "void_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id", "batch_number"], name: "index_laundry_batches_on_business_id_and_batch_number", unique: true
    t.index ["business_id"], name: "index_laundry_batches_on_business_id"
    t.index ["completed_by_id"], name: "index_laundry_batches_on_completed_by_id"
    t.index ["created_by_id"], name: "index_laundry_batches_on_created_by_id"
    t.index ["laundry_branch_id"], name: "index_laundry_batches_on_laundry_branch_id"
    t.index ["operator_id"], name: "index_laundry_batches_on_operator_id"
    t.index ["status"], name: "index_laundry_batches_on_status"
    t.index ["towel_type_id"], name: "index_laundry_batches_on_towel_type_id"
    t.index ["voided_by_id"], name: "index_laundry_batches_on_voided_by_id"
  end

  create_table "laundry_standard_cost_rates", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.decimal "cost_per_towel", precision: 12, scale: 4, null: false
    t.datetime "effective_from", null: false
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "towel_type_id"
    t.index ["business_id", "effective_from"], name: "idx_on_business_id_effective_from_9c5086f2af"
    t.index ["business_id"], name: "index_laundry_standard_cost_rates_on_business_id"
    t.index ["created_by_id"], name: "index_laundry_standard_cost_rates_on_created_by_id"
    t.index ["towel_type_id", "effective_from"], name: "idx_on_towel_type_id_effective_from"
    t.index ["towel_type_id"], name: "index_laundry_standard_cost_rates_on_towel_type_id"
  end

  create_table "messaging_channel_states", force: :cascade do |t|
    t.string "channel", null: false
    t.string "state", default: "closed", null: false
    t.string "reason"
    t.datetime "opened_at"
    t.datetime "reopen_at"
    t.integer "consecutive_failures", default: 0, null: false
    t.date "budget_waived_on"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["channel"], name: "index_messaging_channel_states_on_channel", unique: true
    t.check_constraint "channel::text = ANY (ARRAY['sms'::character varying, 'whatsapp'::character varying, 'email'::character varying]::text[])", name: "messaging_channel_states_channel_check"
    t.check_constraint "reason IS NULL OR (reason::text = ANY (ARRAY['daily_budget'::character varying, 'provider_failures'::character varying, 'manual'::character varying]::text[]))", name: "messaging_channel_states_reason_check"
    t.check_constraint "state::text = ANY (ARRAY['closed'::character varying, 'open'::character varying]::text[])", name: "messaging_channel_states_state_check"
  end

  create_table "messaging_deliveries", force: :cascade do |t|
    t.string "channel", null: false
    t.string "category", null: false
    t.string "template", null: false
    t.string "destination_digest", null: false
    t.string "provider", null: false
    t.string "status", null: false
    t.string "error_code"
    t.bigint "business_id"
    t.datetime "created_at", null: false
    t.string "provider_message_id"
    t.string "idempotency_key"
    t.string "failure_kind"
    t.bigint "fallback_of_id"
    t.string "fallback_reason"
    t.index ["business_id"], name: "index_messaging_deliveries_on_business_id"
    t.index ["channel", "created_at"], name: "index_messaging_deliveries_on_channel_and_created_at"
    t.index ["created_at"], name: "index_messaging_deliveries_on_created_at"
    t.index ["destination_digest", "category", "created_at"], name: "index_messaging_deliveries_on_destination_category_created"
    t.index ["fallback_of_id"], name: "index_messaging_deliveries_on_fallback_of_id", unique: true, where: "(fallback_of_id IS NOT NULL)"
    t.index ["idempotency_key"], name: "index_messaging_deliveries_on_idempotency_key", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["provider", "provider_message_id"], name: "index_messaging_deliveries_on_provider_message_id", unique: true, where: "(provider_message_id IS NOT NULL)"
    t.check_constraint "channel::text = ANY (ARRAY['sms'::character varying, 'whatsapp'::character varying, 'email'::character varying]::text[])", name: "messaging_deliveries_channel_check"
    t.check_constraint "failure_kind IS NULL OR (failure_kind::text = ANY (ARRAY['recipient'::character varying, 'provider'::character varying, 'transient'::character varying]::text[]))", name: "messaging_deliveries_failure_kind_check"
    t.check_constraint "status::text = ANY (ARRAY['sent'::character varying, 'failed'::character varying, 'skipped'::character varying]::text[])", name: "messaging_deliveries_status_check"
  end

  create_table "messaging_delivery_events", force: :cascade do |t|
    t.bigint "delivery_id", null: false
    t.string "provider", null: false
    t.string "provider_event_id", null: false
    t.string "status", null: false
    t.string "failure_kind"
    t.string "error_code"
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.index ["delivery_id"], name: "index_messaging_delivery_events_on_delivery_id"
    t.index ["provider", "provider_event_id"], name: "index_messaging_delivery_events_on_provider_event", unique: true
    t.check_constraint "failure_kind IS NULL OR (failure_kind::text = ANY (ARRAY['recipient'::character varying, 'provider'::character varying, 'transient'::character varying]::text[]))", name: "messaging_delivery_events_failure_kind_check"
    t.check_constraint "status::text = ANY (ARRAY['accepted'::character varying, 'delivered'::character varying, 'read'::character varying, 'failed'::character varying]::text[])", name: "messaging_delivery_events_status_check"
  end

  create_table "notifications", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "notifiable_type"
    t.bigint "notifiable_id"
    t.string "event_type", null: false
    t.string "title", null: false
    t.text "body"
    t.string "severity", default: "info", null: false
    t.jsonb "data", default: {}, null: false
    t.datetime "read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "category"
    t.index ["event_type"], name: "index_notifications_on_event_type"
    t.index ["notifiable_type", "notifiable_id"], name: "index_notifications_on_notifiable"
    t.index ["user_id", "category"], name: "index_notifications_on_user_id_and_category"
    t.index ["user_id", "created_at"], name: "index_notifications_on_user_id_and_created_at"
    t.index ["user_id", "read_at"], name: "index_notifications_on_user_id_and_read_at"
    t.index ["user_id"], name: "index_notifications_on_user_id"
  end

  create_table "obligation_deductions", force: :cascade do |t|
    t.bigint "employee_obligation_id", null: false
    t.bigint "payroll_period_id", null: false
    t.decimal "deducted_amount", precision: 12, scale: 2, null: false
    t.decimal "remaining_before", precision: 12, scale: 2, null: false
    t.decimal "remaining_after", precision: 12, scale: 2, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["employee_obligation_id", "payroll_period_id"], name: "idx_obligation_deductions_unique", unique: true
    t.index ["employee_obligation_id"], name: "index_obligation_deductions_on_employee_obligation_id"
    t.index ["payroll_period_id"], name: "index_obligation_deductions_on_payroll_period_id"
  end

  create_table "obligation_postponements", force: :cascade do |t|
    t.bigint "employee_obligation_id", null: false
    t.bigint "performed_by_id", null: false
    t.string "postponement_type", null: false
    t.integer "original_month", null: false
    t.integer "original_year", null: false
    t.decimal "original_amount", precision: 12, scale: 2, null: false
    t.integer "target_month", null: false
    t.integer "target_year", null: false
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.text "reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["employee_obligation_id", "original_year", "original_month"], name: "idx_obligation_postponements_unique_original", unique: true
    t.index ["employee_obligation_id"], name: "index_obligation_postponements_on_employee_obligation_id"
    t.index ["performed_by_id"], name: "index_obligation_postponements_on_performed_by_id"
  end

  create_table "payment_methods", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.string "name_ar"
    t.string "settlement_type", default: "other", null: false
    t.boolean "active", default: true, null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "supports_refunds", default: true, null: false
    t.boolean "include_in_pos_verification", default: false, null: false
    t.index "business_id, lower((name)::text)", name: "index_payment_methods_on_business_id_and_lower_name", unique: true
    t.index ["business_id", "active", "position"], name: "index_payment_methods_on_business_id_and_active_and_position"
    t.index ["business_id", "settlement_type"], name: "index_payment_methods_on_business_id_and_settlement_type"
    t.index ["business_id"], name: "index_payment_methods_on_business_id"
  end

  create_table "payroll_adjustment_edits", force: :cascade do |t|
    t.bigint "payroll_adjustment_id", null: false
    t.bigint "business_id", null: false
    t.bigint "edited_by_id", null: false
    t.string "old_adjustment_type", null: false
    t.decimal "old_amount", precision: 10, scale: 2, null: false
    t.text "old_reason"
    t.integer "old_period_month", null: false
    t.integer "old_period_year", null: false
    t.string "new_adjustment_type", null: false
    t.decimal "new_amount", precision: 10, scale: 2, null: false
    t.text "new_reason"
    t.integer "new_period_month", null: false
    t.integer "new_period_year", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id"], name: "index_payroll_adjustment_edits_on_business_id"
    t.index ["edited_by_id"], name: "index_payroll_adjustment_edits_on_edited_by_id"
    t.index ["payroll_adjustment_id"], name: "index_payroll_adjustment_edits_on_payroll_adjustment_id"
  end

  create_table "payroll_adjustments", force: :cascade do |t|
    t.string "adjustment_type", null: false
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.datetime "approved_at"
    t.integer "approved_by_id"
    t.integer "business_id", null: false
    t.datetime "created_at", null: false
    t.integer "created_by_id", null: false
    t.integer "payroll_period_id"
    t.integer "period_month", null: false
    t.integer "period_year", null: false
    t.string "reason", null: false
    t.datetime "rejected_at"
    t.integer "rejected_by_id"
    t.text "review_notes"
    t.string "review_status", default: "pending_review", null: false
    t.datetime "reviewed_at"
    t.integer "reviewed_by_id"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.boolean "already_paid", default: false, null: false
    t.string "payment_method"
    t.datetime "paid_at"
    t.string "bulk_batch_id"
    t.string "import_source", default: "manual", null: false
    t.index ["approved_by_id"], name: "index_payroll_adjustments_on_approved_by_id"
    t.index ["bulk_batch_id"], name: "index_payroll_adjustments_on_bulk_batch_id"
    t.index ["business_id", "period_year", "period_month", "user_id"], name: "index_payroll_adjustments_on_period_and_user"
    t.index ["business_id"], name: "index_payroll_adjustments_on_business_id"
    t.index ["created_by_id"], name: "index_payroll_adjustments_on_created_by_id"
    t.index ["payroll_period_id", "review_status"], name: "idx_payroll_adj_period_status"
    t.index ["payroll_period_id", "user_id"], name: "index_payroll_adjustments_on_payroll_period_id_and_user_id"
    t.index ["payroll_period_id"], name: "index_payroll_adjustments_on_payroll_period_id"
    t.index ["rejected_by_id"], name: "index_payroll_adjustments_on_rejected_by_id"
    t.index ["reviewed_by_id"], name: "index_payroll_adjustments_on_reviewed_by_id"
    t.index ["user_id"], name: "index_payroll_adjustments_on_user_id"
  end

  create_table "payroll_audit_logs", force: :cascade do |t|
    t.string "action_type", null: false
    t.integer "actor_id", null: false
    t.datetime "created_at", null: false
    t.string "from_status"
    t.text "metadata"
    t.integer "payroll_period_id"
    t.string "to_status"
    t.datetime "updated_at", null: false
    t.index ["action_type"], name: "index_payroll_audit_logs_on_action_type"
    t.index ["actor_id"], name: "index_payroll_audit_logs_on_actor_id"
    t.index ["payroll_period_id"], name: "index_payroll_audit_logs_on_payroll_period_id"
  end

  create_table "payroll_entries", force: :cascade do |t|
    t.decimal "advances_deducted", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "base_salary", precision: 12, scale: 2, null: false
    t.datetime "created_at", null: false
    t.integer "days_worked", default: 0, null: false
    t.decimal "net_salary", precision: 12, scale: 2, null: false
    t.text "notes"
    t.integer "payroll_period_id", null: false
    t.string "salary_type", null: false
    t.string "status", default: "draft", null: false
    t.decimal "total_bonuses", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "total_deductions", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "total_overtime", precision: 12, scale: 2, default: "0.0", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.integer "working_days", null: false
    t.decimal "obligations_deducted", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "already_paid_total", precision: 12, scale: 2, default: "0.0", null: false
    t.integer "calculated_overtime_minutes", default: 0, null: false
    t.decimal "calculated_overtime_pay", precision: 12, scale: 2, default: "0.0", null: false
    t.integer "approved_overtime_minutes"
    t.decimal "approved_overtime_pay", precision: 12, scale: 2
    t.string "overtime_override_mode"
    t.string "overtime_override_reason"
    t.integer "overtime_overridden_by_id"
    t.datetime "overtime_overridden_at"
    t.boolean "overtime_override_stale", default: false, null: false
    t.boolean "insured", default: false, null: false
    t.decimal "employee_insurance_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "employer_insurance_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.string "insurance_number"
    t.boolean "needs_review", default: false, null: false
    t.jsonb "salary_breakdown"
    t.boolean "recalculation_review_required", default: false, null: false
    t.index ["overtime_overridden_by_id"], name: "index_payroll_entries_on_overtime_overridden_by_id"
    t.index ["payroll_period_id", "user_id"], name: "index_payroll_entries_on_payroll_period_id_and_user_id", unique: true
    t.index ["payroll_period_id"], name: "index_payroll_entries_on_payroll_period_id"
    t.index ["user_id", "status"], name: "index_payroll_entries_on_user_id_and_status"
    t.index ["user_id"], name: "index_payroll_entries_on_user_id"
  end

  create_table "payroll_line_items", force: :cascade do |t|
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.datetime "created_at", null: false
    t.string "description"
    t.string "item_type", null: false
    t.integer "payroll_entry_id", null: false
    t.text "review_notes"
    t.string "review_status", default: "approved", null: false
    t.datetime "reviewed_at"
    t.integer "reviewed_by_id"
    t.bigint "source_id"
    t.string "source_type"
    t.datetime "updated_at", null: false
    t.integer "original_minutes"
    t.integer "permission_minutes"
    t.boolean "already_paid", default: false, null: false
    t.boolean "deduction_waived", default: false, null: false
    t.string "deduction_waiver_reason"
    t.integer "deduction_waived_by_id"
    t.datetime "deduction_waived_at"
    t.boolean "addition_cancelled", default: false, null: false
    t.string "addition_cancellation_reason"
    t.integer "addition_cancelled_by_id"
    t.datetime "addition_cancelled_at"
    t.index ["addition_cancelled_by_id"], name: "index_payroll_line_items_on_addition_cancelled_by_id"
    t.index ["deduction_waived_by_id"], name: "index_payroll_line_items_on_deduction_waived_by_id"
    t.index ["payroll_entry_id", "addition_cancelled"], name: "idx_payroll_line_items_entry_addition_cancelled"
    t.index ["payroll_entry_id", "deduction_waived"], name: "idx_payroll_line_items_entry_waived"
    t.index ["payroll_entry_id", "review_status"], name: "idx_payroll_line_items_entry_status"
    t.index ["payroll_entry_id"], name: "index_payroll_line_items_on_payroll_entry_id"
    t.index ["review_status"], name: "index_payroll_line_items_on_review_status"
    t.index ["reviewed_by_id"], name: "index_payroll_line_items_on_reviewed_by_id"
    t.index ["source_type", "source_id"], name: "index_payroll_line_items_on_source_type_and_source_id"
  end

  create_table "payroll_period_branch_reviews", force: :cascade do |t|
    t.integer "branch_id"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.text "notes"
    t.integer "payroll_period_id", null: false
    t.integer "reviewer_id"
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id"], name: "index_payroll_period_branch_reviews_on_branch_id"
    t.index ["payroll_period_id", "branch_id"], name: "index_payroll_period_branch_reviews_unique", unique: true
    t.index ["payroll_period_id"], name: "index_payroll_period_branch_reviews_on_payroll_period_id"
    t.index ["payroll_period_id"], name: "index_payroll_period_branch_reviews_one_central", unique: true, where: "(branch_id IS NULL)"
    t.index ["reviewer_id"], name: "index_payroll_period_branch_reviews_on_reviewer_id"
  end

  create_table "payroll_periods", force: :cascade do |t|
    t.integer "branch_id"
    t.integer "business_id", null: false
    t.datetime "created_at", null: false
    t.datetime "finalized_at"
    t.integer "finalized_by_id"
    t.datetime "generated_at"
    t.integer "generated_by_id"
    t.integer "period_month", null: false
    t.integer "period_year", null: false
    t.string "status", default: "draft", null: false
    t.datetime "updated_at", null: false
    t.integer "working_days", null: false
    t.index ["branch_id"], name: "index_payroll_periods_on_branch_id"
    t.index ["business_id", "period_year", "period_month"], name: "idx_payroll_periods_business_ym", unique: true
    t.index ["business_id", "period_year", "period_month"], name: "index_payroll_periods_unique", unique: true
    t.index ["business_id"], name: "index_payroll_periods_on_business_id"
    t.index ["finalized_by_id"], name: "index_payroll_periods_on_finalized_by_id"
    t.index ["generated_by_id"], name: "index_payroll_periods_on_generated_by_id"
  end

  create_table "payroll_snapshots", force: :cascade do |t|
    t.bigint "payroll_period_id", null: false
    t.bigint "taken_by_id", null: false
    t.string "trigger", default: "pre_regenerate", null: false
    t.integer "employee_count", default: 0, null: false
    t.decimal "total_net", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "total_base", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "total_overtime", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "total_deductions", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "total_bonuses", precision: 12, scale: 2, default: "0.0", null: false
    t.jsonb "employee_details", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["payroll_period_id", "created_at"], name: "index_payroll_snapshots_on_payroll_period_id_and_created_at"
    t.index ["payroll_period_id"], name: "index_payroll_snapshots_on_payroll_period_id"
    t.index ["taken_by_id"], name: "index_payroll_snapshots_on_taken_by_id"
  end

  create_table "penalty_rules", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "deduction_type", null: false
    t.decimal "deduction_value", precision: 10, scale: 2, null: false
    t.string "rule_type", null: false
    t.integer "shift_id", null: false
    t.integer "threshold_minutes", null: false
    t.datetime "updated_at", null: false
    t.index ["shift_id", "rule_type", "threshold_minutes"], name: "index_penalty_rules_on_shift_type_threshold", unique: true
    t.index ["shift_id"], name: "index_penalty_rules_on_shift_id"
  end

  create_table "pending_audit_event_attempts", force: :cascade do |t|
    t.bigint "pending_audit_event_id", null: false
    t.bigint "business_id", null: false
    t.string "kind", null: false
    t.datetime "started_at", null: false
    t.datetime "finished_at", null: false
    t.string "result", null: false
    t.string "error_class"
    t.jsonb "error_details", default: {}, null: false
    t.datetime "created_at", null: false
    t.index ["business_id"], name: "index_pending_audit_event_attempts_on_business_id"
    t.index ["pending_audit_event_id"], name: "index_pending_audit_event_attempts_on_pending_audit_event_id"
    t.check_constraint "finished_at >= started_at", name: "pending_audit_event_attempts_times_ordered"
    t.check_constraint "kind::text = 'automatic'::text", name: "pending_audit_event_attempts_kind_known"
    t.check_constraint "result::text = ANY (ARRAY['delivered'::character varying::text, 'failed'::character varying::text])", name: "pending_audit_event_attempts_result_known"
  end

  create_table "pending_audit_events", force: :cascade do |t|
    t.uuid "entry_key", null: false
    t.bigint "business_id", null: false
    t.bigint "actor_id", null: false
    t.string "auditable_type", null: false
    t.bigint "auditable_id", null: false
    t.string "action", null: false
    t.jsonb "payload", default: {}, null: false
    t.datetime "attempted_at", null: false
    t.integer "attempts", default: 0, null: false
    t.integer "consecutive_failures", default: 0, null: false
    t.string "last_error"
    t.jsonb "last_error_details", default: {}, null: false
    t.datetime "last_attempt_at"
    t.datetime "next_attempt_at"
    t.datetime "dispatch_claimed_until"
    t.datetime "escalated_at"
    t.datetime "resolved_at"
    t.bigint "audit_log_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_pending_audit_events_on_actor_id"
    t.index ["audit_log_id"], name: "index_pending_audit_events_on_audit_log_id", unique: true
    t.index ["business_id"], name: "index_pending_audit_events_escalated_unresolved", where: "((escalated_at IS NOT NULL) AND (resolved_at IS NULL))"
    t.index ["business_id"], name: "index_pending_audit_events_on_business_id"
    t.index ["entry_key"], name: "index_pending_audit_events_on_entry_key", unique: true
    t.index ["id", "business_id"], name: "index_pending_audit_events_on_id_and_business", unique: true
    t.index ["next_attempt_at"], name: "index_pending_audit_events_due", where: "(resolved_at IS NULL)"
    t.check_constraint "(resolved_at IS NULL) = (audit_log_id IS NULL)", name: "pending_audit_events_resolution_complete"
    t.check_constraint "attempts >= 0 AND consecutive_failures >= 0 AND consecutive_failures <= attempts", name: "pending_audit_events_counters_valid"
    t.check_constraint "resolved_at IS NOT NULL OR next_attempt_at IS NOT NULL", name: "pending_audit_events_unresolved_scheduled"
  end

  create_table "performance_observations", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "employee_id", null: false
    t.bigint "evaluation_criterion_id", null: false
    t.bigint "observed_by_id", null: false
    t.date "observation_date", null: false
    t.string "observation_type", null: false
    t.text "note"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id", "observation_type", "evaluation_criterion_id"], name: "index_observations_on_business_type_criterion"
    t.index ["business_id"], name: "index_performance_observations_on_business_id"
    t.index ["employee_id", "observation_date"], name: "idx_on_employee_id_observation_date_7defa356e1"
    t.index ["employee_id"], name: "index_performance_observations_on_employee_id"
    t.index ["evaluation_criterion_id"], name: "index_performance_observations_on_evaluation_criterion_id"
    t.index ["observed_by_id"], name: "index_performance_observations_on_observed_by_id"
  end

  create_table "performance_review_scores", force: :cascade do |t|
    t.bigint "performance_review_id", null: false
    t.bigint "evaluation_criterion_id", null: false
    t.integer "score", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["evaluation_criterion_id"], name: "index_performance_review_scores_on_evaluation_criterion_id"
    t.index ["performance_review_id", "evaluation_criterion_id"], name: "index_review_scores_on_review_and_criterion", unique: true
    t.index ["performance_review_id"], name: "index_performance_review_scores_on_performance_review_id"
  end

  create_table "performance_reviews", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "employee_id", null: false
    t.bigint "department_id", null: false
    t.bigint "reviewer_id", null: false
    t.integer "review_month", null: false
    t.integer "review_year", null: false
    t.string "review_period"
    t.string "status", default: "draft", null: false
    t.decimal "average_score", precision: 4, scale: 2
    t.text "notes"
    t.datetime "finalized_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "branch_id"
    t.index ["branch_id"], name: "index_performance_reviews_on_branch_id"
    t.index ["business_id", "branch_id"], name: "index_performance_reviews_on_business_id_and_branch_id"
    t.index ["business_id", "review_year", "review_month"], name: "idx_on_business_id_review_year_review_month_fad3bf3d11"
    t.index ["business_id", "status"], name: "index_performance_reviews_on_business_id_and_status"
    t.index ["business_id"], name: "index_performance_reviews_on_business_id"
    t.index ["department_id", "review_year", "review_month"], name: "idx_on_department_id_review_year_review_month_4e53278bd0"
    t.index ["department_id"], name: "index_performance_reviews_on_department_id"
    t.index ["employee_id", "review_year", "review_month"], name: "idx_on_employee_id_review_year_review_month_7c271668da"
    t.index ["employee_id"], name: "index_performance_reviews_on_employee_id"
    t.index ["reviewer_id"], name: "index_performance_reviews_on_reviewer_id"
  end

  create_table "permission_role_branch_scopes", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "permission_role_id", null: false
    t.string "permission", null: false
    t.bigint "branch_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id"], name: "index_permission_role_branch_scopes_on_branch_id"
    t.index ["business_id"], name: "index_permission_role_branch_scopes_on_business_id"
    t.index ["permission_role_id", "permission", "branch_id"], name: "index_permission_role_branch_scopes_unique", unique: true
    t.check_constraint "permission::text <> ''::text", name: "permission_role_branch_scopes_permission_present"
  end

  create_table "permission_role_warehouse_scopes", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "permission_role_id", null: false
    t.string "permission", null: false
    t.bigint "warehouse_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id"], name: "index_permission_role_warehouse_scopes_on_business_id"
    t.index ["permission_role_id", "permission", "warehouse_id"], name: "index_permission_role_warehouse_scopes_unique", unique: true
    t.index ["warehouse_id"], name: "index_permission_role_warehouse_scopes_on_warehouse_id"
    t.check_constraint "permission::text <> ''::text", name: "permission_role_warehouse_scopes_permission_present"
  end

  create_table "permission_roles", force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.integer "business_id", null: false
    t.jsonb "permissions", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "permission_scopes", default: {}, null: false
    t.string "role_type"
    t.string "workspace", default: "management", null: false
    t.index ["business_id", "name"], name: "index_permission_roles_on_business_id_and_name", unique: true
    t.index ["business_id"], name: "index_permission_roles_on_business_id"
    t.index ["id", "business_id"], name: "index_permission_roles_on_id_and_business_id", unique: true
    t.index ["workspace"], name: "index_permission_roles_on_workspace"
  end

  create_table "phone_session_generation_events", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "generation_before", null: false
    t.bigint "generation_after", null: false
    t.string "cause", null: false
    t.integer "revoked_count", null: false
    t.datetime "created_at", null: false
    t.index ["business_id", "created_at"], name: "index_phone_session_generation_events_on_business_and_created"
    t.check_constraint "cause::text = ANY (ARRAY['business_deactivated'::character varying, 'feature_disabled'::character varying, 'phone_country_changed'::character varying]::text[])", name: "phone_session_generation_events_cause_check"
    t.check_constraint "generation_after = (generation_before + 1)", name: "phone_session_generation_events_step"
    t.check_constraint "revoked_count >= 0", name: "phone_session_generation_events_revoked_count_check"
  end

  create_table "phone_sign_in_switch", id: { type: :integer, limit: 2, default: nil }, force: :cascade do |t|
    t.boolean "enabled", default: false, null: false
    t.bigint "generation", null: false
    t.datetime "changed_at", null: false
    t.check_constraint "generation >= 1", name: "phone_sign_in_switch_generation_positive"
    t.check_constraint "id = 1", name: "phone_sign_in_switch_singleton"
  end

  create_table "phone_sign_in_switch_events", force: :cascade do |t|
    t.string "change", null: false
    t.boolean "enabled_before"
    t.boolean "enabled_after", null: false
    t.bigint "generation_before"
    t.bigint "generation_after", null: false
    t.string "operator", limit: 100, null: false
    t.bigint "actor_id"
    t.text "reason", null: false
    t.integer "revoked_count", null: false
    t.datetime "created_at", null: false
    t.check_constraint "change::text = 'initialized'::text AND enabled_before IS NULL AND generation_before IS NULL AND enabled_after = false AND revoked_count = 0 OR change::text = 'enabled'::text AND enabled_before IS FALSE AND enabled_after AND NOT generation_before IS DISTINCT FROM generation_after AND revoked_count = 0 OR change::text = 'disabled'::text AND enabled_before IS TRUE AND NOT enabled_after AND generation_before IS NOT NULL AND generation_after = (generation_before + 1)", name: "phone_sign_in_switch_events_shape"
    t.check_constraint "revoked_count >= 0", name: "phone_sign_in_switch_events_revoked_count_check"
  end

  create_table "pos_import_ignored_rows", force: :cascade do |t|
    t.bigint "pos_import_id", null: false
    t.bigint "business_id", null: false
    t.bigint "ignored_by_id", null: false
    t.integer "row_number", null: false
    t.text "reason", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id"], name: "index_pos_import_ignored_rows_on_business_id"
    t.index ["ignored_by_id"], name: "index_pos_import_ignored_rows_on_ignored_by_id"
    t.index ["pos_import_id", "row_number"], name: "idx_pos_import_ignored_rows_on_import_and_row", unique: true
    t.index ["pos_import_id"], name: "index_pos_import_ignored_rows_on_pos_import_id"
  end

  create_table "pos_imports", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "imported_by_id", null: false
    t.string "file_name", null: false
    t.string "status", default: "pending", null: false
    t.integer "total_rows", default: 0, null: false
    t.integer "imported_rows", default: 0, null: false
    t.integer "duplicate_rows", default: 0, null: false
    t.integer "invalid_rows", default: 0, null: false
    t.integer "unknown_terminal_rows", default: 0, null: false
    t.integer "expenses_created_count", default: 0, null: false
    t.decimal "total_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "total_fees", precision: 12, scale: 2, default: "0.0", null: false
    t.jsonb "preview_data", default: {}
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "ignored_rows", default: 0, null: false
    t.decimal "ignored_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.index ["business_id"], name: "index_pos_imports_on_business_id"
    t.index ["imported_by_id"], name: "index_pos_imports_on_imported_by_id"
    t.index ["status"], name: "index_pos_imports_on_status"
  end

  create_table "pos_terminals", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "branch_id", null: false
    t.string "terminal_id", null: false
    t.string "label"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id"], name: "index_pos_terminals_on_branch_id"
    t.index ["business_id", "terminal_id"], name: "index_pos_terminals_on_business_id_and_terminal_id", unique: true
    t.index ["business_id"], name: "index_pos_terminals_on_business_id"
  end

  create_table "pos_transactions", force: :cascade do |t|
    t.bigint "pos_import_id", null: false
    t.bigint "business_id", null: false
    t.bigint "branch_id", null: false
    t.string "transaction_id", null: false
    t.string "reference_number"
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.string "payment_method"
    t.string "status", null: false
    t.datetime "transaction_date", null: false
    t.datetime "provider_created_at"
    t.string "terminal_id", null: false
    t.decimal "fees", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "administrative_fees", precision: 12, scale: 2, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id"], name: "index_pos_transactions_on_branch_id"
    t.index ["business_id", "branch_id", "transaction_date"], name: "index_pos_transactions_on_business_branch_date"
    t.index ["business_id", "transaction_id"], name: "index_pos_transactions_on_business_id_and_transaction_id", unique: true
    t.index ["business_id"], name: "index_pos_transactions_on_business_id"
    t.index ["pos_import_id"], name: "index_pos_transactions_on_pos_import_id"
    t.index ["status"], name: "index_pos_transactions_on_status"
    t.index ["terminal_id"], name: "index_pos_transactions_on_terminal_id"
    t.index ["transaction_date"], name: "index_pos_transactions_on_transaction_date"
  end

  create_table "product_barcodes", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.string "barcode", null: false
    t.string "barcode_type", null: false
    t.boolean "is_primary", default: false, null: false
    t.bigint "variant_id"
    t.datetime "created_at", null: false
    t.bigint "business_id", null: false
    t.index "business_id, lower((barcode)::text)", name: "index_product_barcodes_on_business_id_lower_barcode", unique: true
    t.index ["product_id"], name: "index_product_barcodes_on_product_id"
  end

  create_table "product_categories", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "description"
    t.boolean "active", default: true, null: false
    t.index "business_id, lower((name)::text)", name: "index_product_categories_on_business_id_and_lower_name", unique: true
    t.index ["business_id"], name: "index_product_categories_on_business_id"
  end

  create_table "product_images", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "product_id", null: false
    t.integer "position", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id"], name: "index_product_images_on_business_id"
    t.index ["product_id", "position"], name: "index_product_images_on_product_id_and_position"
    t.check_constraint "\"position\" > 0", name: "product_images_position_positive"
  end

  create_table "product_packaging_levels", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "product_id", null: false
    t.integer "position", null: false
    t.string "package_unit", null: false
    t.decimal "contains_quantity", precision: 12, scale: 3, null: false
    t.decimal "base_quantity", precision: 16, scale: 3, null: false
    t.string "status", default: "active", null: false
    t.datetime "retired_at"
    t.bigint "retired_by_id"
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id"], name: "index_product_packaging_levels_on_business_id"
    t.index ["created_by_id"], name: "index_product_packaging_levels_on_created_by_id"
    t.index ["id", "product_id"], name: "index_product_packaging_levels_on_id_and_product", unique: true
    t.index ["product_id", "package_unit"], name: "index_product_packaging_levels_active_unit", unique: true, where: "((status)::text = 'active'::text)"
    t.index ["product_id", "position"], name: "index_product_packaging_levels_active_position", unique: true, where: "((status)::text = 'active'::text)"
    t.index ["retired_by_id"], name: "index_product_packaging_levels_on_retired_by_id"
    t.check_constraint "(status::text = 'retired'::text) = (retired_at IS NOT NULL)", name: "product_packaging_levels_retired_at"
    t.check_constraint "\"position\" = 1 OR contains_quantity = trunc(contains_quantity)", name: "product_packaging_levels_outer_whole"
    t.check_constraint "\"position\" >= 1 AND \"position\" <= 4", name: "product_packaging_levels_position_range"
    t.check_constraint "base_quantity > 0::numeric", name: "product_packaging_levels_base_positive"
    t.check_constraint "contains_quantity > 0::numeric", name: "product_packaging_levels_contains_positive"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying::text, 'retired'::character varying::text])", name: "product_packaging_levels_status_check"
  end

  create_table "product_variants", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.string "name", null: false
    t.string "sku"
    t.integer "position", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id", "position"], name: "index_product_variants_on_product_id_and_position"
    t.index ["product_id"], name: "index_product_variants_on_product_id"
  end

  create_table "product_warehouse_settings", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.bigint "warehouse_id", null: false
    t.decimal "low_stock_level", precision: 12, scale: 3, default: "0.0", null: false
    t.decimal "reorder_quantity", precision: 12, scale: 3, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "status", default: "active", null: false
    t.boolean "receive_low_stock_notification", default: true, null: false
    t.bigint "business_id", null: false
    t.datetime "status_changed_at"
    t.bigint "status_changed_by_id"
    t.text "status_reason"
    t.bigint "created_by_id"
    t.bigint "updated_by_id"
    t.boolean "exclude_from_low_stock_alerts", default: false, null: false
    t.index ["business_id", "warehouse_id", "status"], name: "index_pws_on_business_warehouse_status"
    t.index ["product_id", "warehouse_id"], name: "idx_on_product_id_warehouse_id_c543ed27c8", unique: true
    t.index ["product_id"], name: "index_product_warehouse_settings_on_product_id"
    t.index ["warehouse_id"], name: "index_product_warehouse_settings_on_warehouse_id"
    t.check_constraint "low_stock_level >= 0::numeric AND reorder_quantity >= 0::numeric", name: "pws_quantities_non_negative"
    t.check_constraint "status::text = 'active'::text OR status_changed_at IS NOT NULL", name: "pws_inactive_has_change_time"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying::text, 'inactive'::character varying::text])", name: "pws_status_known"
  end

  create_table "products", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "brand_id"
    t.bigint "product_category_id"
    t.string "name", null: false
    t.string "sku", null: false
    t.string "barcode"
    t.decimal "initial_cost_price", precision: 16, scale: 8, default: "0.0", null: false
    t.decimal "last_purchase_price", precision: 16, scale: 8
    t.decimal "average_cost_price", precision: 16, scale: 8, default: "0.0", null: false
    t.decimal "low_stock_level", precision: 12, scale: 3, default: "0.0", null: false
    t.decimal "reorder_quantity", precision: 12, scale: 3, default: "0.0", null: false
    t.decimal "selling_markup_percentage", precision: 8, scale: 2, default: "0.0", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "default_supplier_id"
    t.boolean "track_inventory", default: true, null: false
    t.boolean "receive_low_stock_notification", default: true, null: false
    t.integer "reorder_level", default: 0, null: false
    t.bigint "parent_product_id"
    t.boolean "active", default: true, null: false
    t.datetime "archived_at"
    t.string "unit_of_measure", default: "pieces", null: false
    t.decimal "measure_amount", precision: 12, scale: 3
    t.datetime "unit_converted_at"
    t.index "business_id, lower((barcode)::text)", name: "index_products_on_business_id_and_lower_barcode", unique: true, where: "((barcode IS NOT NULL) AND ((barcode)::text <> ''::text))"
    t.index "business_id, lower((sku)::text)", name: "index_products_on_business_id_and_lower_sku", unique: true
    t.index ["brand_id"], name: "index_products_on_brand_id"
    t.index ["business_id", "active"], name: "index_products_on_business_id_and_active"
    t.index ["business_id", "parent_product_id"], name: "index_products_on_business_id_and_parent_product_id"
    t.index ["business_id"], name: "index_products_on_business_id"
    t.index ["default_supplier_id"], name: "index_products_on_default_supplier_id"
    t.index ["parent_product_id"], name: "index_products_on_parent_product_id"
    t.index ["product_category_id"], name: "index_products_on_product_category_id"
    t.check_constraint "measure_amount IS NULL OR measure_amount > 0::numeric", name: "products_measure_amount_positive"
  end

  create_table "purchase_request_advances", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "purchase_request_id", null: false
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.string "source_kind", null: false
    t.bigint "custody_account_id"
    t.date "paid_on", null: false
    t.string "reference"
    t.text "notes"
    t.string "status", default: "pending", null: false
    t.string "idempotency_key"
    t.bigint "created_by_id"
    t.bigint "confirmed_by_id"
    t.datetime "confirmed_at"
    t.bigint "cancelled_by_id"
    t.datetime "cancelled_at"
    t.text "cancellation_reason"
    t.bigint "reversed_by_id"
    t.datetime "reversed_at"
    t.text "reversal_reason"
    t.bigint "financial_settlement_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "recipient_custody_account_id"
    t.bigint "funding_transaction_id"
    t.bigint "funding_reversal_transaction_id"
    t.index ["business_id", "idempotency_key"], name: "index_pr_advances_on_business_and_idempotency_key", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["business_id"], name: "index_purchase_request_advances_on_business_id"
    t.index ["cancelled_by_id"], name: "index_purchase_request_advances_on_cancelled_by_id"
    t.index ["confirmed_by_id"], name: "index_purchase_request_advances_on_confirmed_by_id"
    t.index ["created_by_id"], name: "index_purchase_request_advances_on_created_by_id"
    t.index ["custody_account_id"], name: "index_purchase_request_advances_on_custody_account_id"
    t.index ["financial_settlement_id"], name: "index_purchase_request_advances_on_financial_settlement_id", unique: true
    t.index ["funding_reversal_transaction_id"], name: "idx_on_funding_reversal_transaction_id_4f4bfae67c", unique: true
    t.index ["funding_transaction_id"], name: "index_purchase_request_advances_on_funding_transaction_id", unique: true
    t.index ["purchase_request_id", "status"], name: "idx_on_purchase_request_id_status_fd0ad49a4e"
    t.index ["purchase_request_id"], name: "index_purchase_request_advances_on_purchase_request_id"
    t.index ["recipient_custody_account_id"], name: "idx_on_recipient_custody_account_id_036d512a54"
    t.index ["reversed_by_id"], name: "index_purchase_request_advances_on_reversed_by_id"
    t.check_constraint "amount > 0::numeric", name: "pr_advances_amount_positive"
    t.check_constraint "recipient_custody_account_id IS NULL OR recipient_custody_account_id <> custody_account_id", name: "pr_advances_recipient_differs_from_source"
  end

  create_table "purchase_request_items", force: :cascade do |t|
    t.bigint "purchase_request_id", null: false
    t.bigint "product_id", null: false
    t.decimal "quantity", precision: 12, scale: 3, null: false
    t.decimal "unit_price", precision: 16, scale: 8, null: false
    t.decimal "total_cost", precision: 14, scale: 4, default: "0.0", null: false
    t.bigint "source_warehouse_id"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "supplier_id"
    t.decimal "entered_quantity", precision: 12, scale: 3
    t.bigint "packaging_level_id"
    t.decimal "entered_unit_price", precision: 16, scale: 8
    t.string "unit_of_measure"
    t.index ["packaging_level_id"], name: "index_purchase_request_items_on_packaging_level_id"
    t.index ["product_id"], name: "index_purchase_request_items_on_product_id"
    t.index ["purchase_request_id"], name: "index_purchase_request_items_on_purchase_request_id"
    t.index ["source_warehouse_id"], name: "index_purchase_request_items_on_source_warehouse_id"
    t.index ["supplier_id"], name: "index_purchase_request_items_on_supplier_id"
    t.check_constraint "entered_quantity IS NULL OR entered_quantity > 0::numeric", name: "purchase_request_items_entered_quantity_positive"
  end

  create_table "purchase_requests", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "supplier_id"
    t.string "status", default: "draft", null: false
    t.string "request_number", null: false
    t.string "source"
    t.bigint "created_by_id"
    t.text "notes"
    t.string "idempotency_key"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "submitted_at"
    t.bigint "submitted_by_id"
    t.datetime "approved_at"
    t.bigint "approved_by_id"
    t.datetime "rejected_at"
    t.bigint "rejected_by_id"
    t.text "rejection_reason"
    t.datetime "cancelled_at"
    t.bigint "cancelled_by_id"
    t.text "cancellation_reason"
    t.datetime "closed_remaining_at"
    t.bigint "closed_remaining_by_id"
    t.text "close_remaining_reason"
    t.bigint "warehouse_id"
    t.bigint "responsible_employee_id"
    t.index "idempotency_key, COALESCE(warehouse_id, (0)::bigint)", name: "index_purchase_requests_on_idem_key_warehouse_no_supplier", unique: true, where: "((idempotency_key IS NOT NULL) AND (supplier_id IS NULL))"
    t.index ["approved_by_id"], name: "index_purchase_requests_on_approved_by_id"
    t.index ["business_id", "request_number"], name: "index_purchase_requests_on_business_id_and_request_number", unique: true
    t.index ["business_id"], name: "index_purchase_requests_on_business_id"
    t.index ["cancelled_by_id"], name: "index_purchase_requests_on_cancelled_by_id"
    t.index ["closed_remaining_by_id"], name: "index_purchase_requests_on_closed_remaining_by_id"
    t.index ["created_by_id"], name: "index_purchase_requests_on_created_by_id"
    t.index ["idempotency_key", "supplier_id"], name: "index_purchase_requests_on_idem_key_and_supplier", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["rejected_by_id"], name: "index_purchase_requests_on_rejected_by_id"
    t.index ["responsible_employee_id"], name: "index_purchase_requests_on_responsible_employee_id"
    t.index ["submitted_by_id"], name: "index_purchase_requests_on_submitted_by_id"
    t.index ["supplier_id"], name: "index_purchase_requests_on_supplier_id"
    t.index ["warehouse_id"], name: "index_purchase_requests_on_warehouse_id"
  end

  create_table "recurring_expense_allocations", force: :cascade do |t|
    t.bigint "recurring_expense_id", null: false
    t.bigint "branch_id", null: false
    t.decimal "allocation_percentage", precision: 5, scale: 2, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id"], name: "index_recurring_expense_allocations_on_branch_id"
    t.index ["recurring_expense_id", "branch_id"], name: "index_recurring_allocations_on_recurring_and_branch", unique: true
    t.index ["recurring_expense_id"], name: "index_recurring_expense_allocations_on_recurring_expense_id"
  end

  create_table "recurring_expenses", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "branch_id"
    t.bigint "expense_category_id", null: false
    t.bigint "expense_type_id"
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.string "frequency", null: false
    t.date "start_date", null: false
    t.date "end_date"
    t.date "next_run_on", null: false
    t.date "last_generated_on"
    t.boolean "active", default: true, null: false
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "notes"
    t.index ["branch_id"], name: "index_recurring_expenses_on_branch_id"
    t.index ["business_id", "active", "next_run_on"], name: "idx_on_business_id_active_next_run_on_34340a316c"
    t.index ["business_id"], name: "index_recurring_expenses_on_business_id"
    t.index ["created_by_id"], name: "index_recurring_expenses_on_created_by_id"
    t.index ["expense_category_id"], name: "index_recurring_expenses_on_expense_category_id"
    t.index ["expense_type_id"], name: "index_recurring_expenses_on_expense_type_id"
  end

  create_table "registration_request_profiles", force: :cascade do |t|
    t.bigint "registration_request_id", null: false
    t.string "full_name"
    t.string "national_id"
    t.date "identity_card_expiry_date"
    t.date "date_of_birth"
    t.string "phone_number"
    t.text "address"
    t.string "job_title"
    t.date "hire_date"
    t.string "emergency_contact_name"
    t.string "emergency_contact_phone"
    t.string "emergency_contact_relationship"
    t.text "applicant_notes"
    t.datetime "redacted_at"
    t.datetime "created_at", null: false
    t.string "email"
    t.index ["registration_request_id"], name: "index_registration_request_profiles_on_registration_request_id", unique: true
  end

  create_table "registration_requests", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "registration_link_id"
    t.string "status", default: "pending_review", null: false
    t.string "first_name"
    t.string "last_name"
    t.string "phone_number"
    t.string "email"
    t.string "contact_digest"
    t.string "verified_channel"
    t.datetime "contact_verified_at"
    t.string "submitted_ip_digest"
    t.bigint "reviewed_by_id"
    t.datetime "reviewed_at"
    t.text "decision_note"
    t.bigint "user_id"
    t.datetime "expires_at", null: false
    t.datetime "redacted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "source", default: "link", null: false
    t.index ["business_id", "contact_digest", "reviewed_at"], name: "index_registration_requests_on_reapply_lookup"
    t.index ["business_id", "contact_digest"], name: "index_registration_requests_one_open_per_contact", unique: true, where: "((status)::text = 'pending_review'::text)"
    t.index ["business_id", "status", "created_at"], name: "idx_on_business_id_status_created_at_e1016f1bc1"
    t.index ["registration_link_id"], name: "index_registration_requests_on_registration_link_id"
    t.index ["reviewed_by_id"], name: "index_registration_requests_on_reviewed_by_id"
    t.index ["status", "expires_at"], name: "index_registration_requests_on_status_and_expires_at"
    t.index ["user_id"], name: "index_registration_requests_on_user_id"
    t.check_constraint "redacted_at IS NOT NULL OR first_name IS NOT NULL AND last_name IS NOT NULL AND contact_digest IS NOT NULL", name: "registration_requests_unredacted_complete"
    t.check_constraint "(verified_channel IS NULL) = (contact_verified_at IS NULL)", name: "registration_requests_verification_complete"
    t.check_constraint "redacted_at IS NOT NULL OR phone_number IS NOT NULL OR email IS NOT NULL", name: "registration_requests_contact_present"
    t.check_constraint "source::text <> 'link'::text OR registration_link_id IS NOT NULL", name: "registration_requests_link_source_has_link"
    t.check_constraint "source::text <> 'link'::text OR verified_channel IS NOT NULL AND contact_verified_at IS NOT NULL", name: "registration_requests_link_verified"
    t.check_constraint "source::text = ANY (ARRAY['link'::character varying, 'directory'::character varying]::text[])", name: "registration_requests_source_check"
    t.check_constraint "status::text <> 'approved'::text OR user_id IS NOT NULL AND reviewed_by_id IS NOT NULL", name: "registration_requests_approved_has_user"
    t.check_constraint "status::text <> 'rejected'::text OR redacted_at IS NOT NULL OR reviewed_by_id IS NOT NULL AND decision_note IS NOT NULL", name: "registration_requests_rejected_has_note"
    t.check_constraint "status::text = ANY (ARRAY['pending_review'::character varying, 'approved'::character varying, 'rejected'::character varying, 'expired'::character varying]::text[])", name: "registration_requests_status_check"
    t.check_constraint "verified_channel::text = ANY (ARRAY['sms'::character varying, 'whatsapp'::character varying, 'email'::character varying]::text[])", name: "registration_requests_channel_check"
  end

  create_table "remaining_deposit_balance_transactions", force: :cascade do |t|
    t.bigint "remaining_deposit_balance_id", null: false
    t.string "transaction_type", null: false
    t.decimal "amount", precision: 12, scale: 2
    t.bigint "performed_by_id", null: false
    t.bigint "previous_responsible_user_id"
    t.bigint "new_responsible_user_id"
    t.text "notes"
    t.datetime "created_at", null: false
    t.bigint "payment_method_id"
    t.string "reference_number"
    t.bigint "bank_dispute_id"
    t.bigint "custody_transaction_id"
    t.index ["bank_dispute_id"], name: "idx_on_bank_dispute_id_9a77f70cc7"
    t.index ["custody_transaction_id"], name: "idx_rdbt_on_custody_transaction_id", unique: true
    t.index ["new_responsible_user_id"], name: "idx_rdbt_on_new_user_id"
    t.index ["payment_method_id"], name: "idx_on_payment_method_id_43b68ad05c"
    t.index ["performed_by_id"], name: "idx_rdbt_on_performed_by_id"
    t.index ["previous_responsible_user_id"], name: "idx_rdbt_on_prev_user_id"
    t.index ["remaining_deposit_balance_id"], name: "idx_rdbt_on_rdb_id"
    t.index ["transaction_type"], name: "idx_rdbt_on_type"
  end

  create_table "remaining_deposit_balances", force: :cascade do |t|
    t.bigint "daily_reconciliation_id", null: false
    t.bigint "till_deposit_id"
    t.bigint "responsible_user_id", null: false
    t.bigint "created_by_id", null: false
    t.bigint "business_id", null: false
    t.bigint "branch_id", null: false
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.string "status", default: "open", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "remaining_amount", precision: 12, scale: 2, null: false
    t.datetime "closed_at"
    t.index ["branch_id"], name: "index_rdb_on_branch_id"
    t.index ["business_id", "status"], name: "index_rdb_on_business_and_status"
    t.index ["business_id"], name: "index_rdb_on_business_id"
    t.index ["created_by_id"], name: "index_rdb_on_created_by_id"
    t.index ["daily_reconciliation_id"], name: "index_rdb_on_daily_reconciliation_id"
    t.index ["responsible_user_id"], name: "index_rdb_on_responsible_user_id"
    t.index ["status"], name: "index_rdb_on_status"
    t.index ["till_deposit_id"], name: "index_rdb_on_till_deposit_id"
  end

  create_table "salary_payment_holds", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "user_id", null: false
    t.date "effective_from", null: false
    t.string "reason", null: false
    t.text "notes"
    t.bigint "created_by_id", null: false
    t.datetime "released_at"
    t.bigint "released_by_id"
    t.text "release_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id"], name: "index_salary_payment_holds_on_business_id"
    t.index ["created_by_id"], name: "index_salary_payment_holds_on_created_by_id"
    t.index ["released_by_id"], name: "index_salary_payment_holds_on_released_by_id"
    t.index ["user_id"], name: "index_salary_payment_holds_on_user_id"
    t.index ["user_id"], name: "index_salary_payment_holds_one_active_per_user", unique: true, where: "(released_at IS NULL)"
    t.check_constraint "(released_at IS NULL) = (released_by_id IS NULL)", name: "salary_payment_holds_release_complete"
    t.check_constraint "reason::text = ANY (ARRAY['missing_documents'::character varying::text, 'incomplete_hiring_paperwork'::character varying::text, 'pending_hr_review'::character varying::text, 'administrative_issue'::character varying::text, 'other'::character varying::text])", name: "salary_payment_holds_reason_known"
  end

  create_table "salary_payment_withholdings", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "payroll_entry_id", null: false
    t.bigint "salary_payment_hold_id", null: false
    t.datetime "withheld_at", null: false
    t.bigint "withheld_by_id", null: false
    t.datetime "disbursed_at"
    t.bigint "disbursed_by_id"
    t.text "disbursement_note"
    t.datetime "voided_at"
    t.bigint "voided_by_id"
    t.text "void_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id"], name: "index_salary_payment_withholdings_on_business_id"
    t.index ["disbursed_by_id"], name: "index_salary_payment_withholdings_on_disbursed_by_id"
    t.index ["payroll_entry_id"], name: "index_salary_payment_withholdings_on_payroll_entry_id"
    t.index ["payroll_entry_id"], name: "index_salary_payment_withholdings_one_live_per_entry", unique: true, where: "(voided_at IS NULL)"
    t.index ["salary_payment_hold_id"], name: "index_salary_payment_withholdings_on_salary_payment_hold_id"
    t.index ["voided_by_id"], name: "index_salary_payment_withholdings_on_voided_by_id"
    t.index ["withheld_by_id"], name: "index_salary_payment_withholdings_on_withheld_by_id"
    t.check_constraint "(disbursed_at IS NULL) = (disbursed_by_id IS NULL)", name: "salary_payment_withholdings_disbursement_complete"
    t.check_constraint "(voided_at IS NULL) = (voided_by_id IS NULL)", name: "salary_payment_withholdings_void_complete"
    t.check_constraint "disbursed_at IS NULL OR voided_at IS NULL", name: "salary_payment_withholdings_not_disbursed_and_voided"
  end

  create_table "salary_profiles", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.decimal "base_amount", precision: 12, scale: 2, null: false
    t.datetime "created_at", null: false
    t.string "currency", default: "SAR", null: false
    t.date "effective_from", null: false
    t.decimal "overtime_multiplier", precision: 4, scale: 2
    t.string "salary_type", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["user_id", "active"], name: "index_salary_profiles_on_user_id_and_active"
    t.index ["user_id"], name: "index_salary_profiles_on_user_id"
  end

  create_table "sales_imports", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "imported_by_id", null: false
    t.string "file_name", null: false
    t.string "status", default: "pending", null: false
    t.jsonb "column_mapping", default: {}, null: false
    t.integer "total_rows", default: 0, null: false
    t.integer "failed_rows", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "matched_rows", default: 0, null: false
    t.integer "unmatched_rows", default: 0, null: false
    t.integer "dr_count", default: 0, null: false
    t.jsonb "preview_data", default: {}, null: false
    t.integer "duplicate_rows", default: 0, null: false
    t.index ["business_id"], name: "index_sales_imports_on_business_id"
    t.index ["imported_by_id"], name: "index_sales_imports_on_imported_by_id"
    t.index ["status"], name: "index_sales_imports_on_status"
  end

  create_table "sales_transactions", force: :cascade do |t|
    t.bigint "sales_import_id", null: false
    t.bigint "business_id", null: false
    t.date "transaction_date", null: false
    t.string "cashier_name", null: false
    t.string "payment_method_name", null: false
    t.decimal "amount", precision: 15, scale: 4, null: false
    t.string "reference_number"
    t.string "transaction_id"
    t.jsonb "raw_data", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "branch_name"
    t.bigint "daily_reconciliation_id"
    t.string "sale_number"
    t.bigint "branch_id"
    t.decimal "fees", precision: 15, scale: 4
    t.string "product_name"
    t.string "status", default: "successful", null: false
    t.datetime "superseded_at"
    t.string "terminal_id"
    t.time "transaction_time"
    t.string "transaction_type", default: "sale", null: false
    t.index ["branch_id"], name: "index_sales_transactions_on_branch_id"
    t.index ["branch_name"], name: "index_sales_transactions_on_branch_name"
    t.index ["business_id", "reference_number"], name: "idx_pos_txn_business_reference_unique", unique: true, where: "(reference_number IS NOT NULL)"
    t.index ["business_id", "transaction_id"], name: "idx_pos_txn_business_transaction_id_unique", unique: true, where: "((transaction_id IS NOT NULL) AND (superseded_at IS NULL))"
    t.index ["business_id"], name: "index_sales_transactions_on_business_id"
    t.index ["cashier_name"], name: "index_sales_transactions_on_cashier_name"
    t.index ["daily_reconciliation_id"], name: "index_sales_transactions_on_daily_reconciliation_id"
    t.index ["payment_method_name"], name: "index_sales_transactions_on_payment_method_name"
    t.index ["sale_number"], name: "index_sales_transactions_on_sale_number"
    t.index ["sales_import_id"], name: "index_sales_transactions_on_sales_import_id"
    t.index ["status"], name: "index_sales_transactions_on_status"
    t.index ["superseded_at"], name: "index_sales_transactions_on_superseded_at"
    t.index ["terminal_id"], name: "index_sales_transactions_on_terminal_id"
    t.index ["transaction_date"], name: "index_sales_transactions_on_transaction_date"
  end

  create_table "services", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.decimal "expected_towel_usage", precision: 8, scale: 2, default: "0.0", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id", "name"], name: "index_services_on_business_id_and_name", unique: true
    t.index ["business_id"], name: "index_services_on_business_id"
  end

  create_table "shift_assignments", force: :cascade do |t|
    t.integer "branch_id"
    t.datetime "created_at", null: false
    t.date "effective_from", null: false
    t.date "effective_to"
    t.integer "shift_id", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.bigint "created_by_id"
    t.bigint "ended_by_id"
    t.bigint "shift_rule_profile_id"
    t.bigint "source_template_id"
    t.string "assignment_kind", default: "regular", null: false
    t.text "reason"
    t.index ["assignment_kind"], name: "index_shift_assignments_on_assignment_kind"
    t.index ["branch_id"], name: "index_shift_assignments_on_branch_id"
    t.index ["created_by_id"], name: "index_shift_assignments_on_created_by_id"
    t.index ["ended_by_id"], name: "index_shift_assignments_on_ended_by_id"
    t.index ["shift_id"], name: "index_shift_assignments_on_shift_id"
    t.index ["shift_rule_profile_id"], name: "index_shift_assignments_on_shift_rule_profile_id"
    t.index ["source_template_id"], name: "index_shift_assignments_on_source_template_id"
    t.index ["user_id", "branch_id"], name: "index_shift_assignments_on_user_id_and_branch_id"
    t.index ["user_id", "effective_from"], name: "index_shift_assignments_on_user_id_and_effective_from"
    t.index ["user_id"], name: "index_shift_assignments_on_user_id"
  end

  create_table "shift_rule_profiles", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.text "description"
    t.decimal "expected_work_hours", precision: 5, scale: 2
    t.integer "break_minutes"
    t.integer "late_grace_minutes"
    t.integer "early_leave_grace_minutes"
    t.boolean "overtime_enabled", default: true, null: false
    t.decimal "overtime_multiplier", precision: 5, scale: 2
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id", "name"], name: "index_shift_rule_profiles_on_business_id_and_name", unique: true
    t.index ["business_id"], name: "index_shift_rule_profiles_on_business_id"
  end

  create_table "shift_template_entries", force: :cascade do |t|
    t.bigint "shift_template_id", null: false
    t.bigint "shift_id", null: false
    t.bigint "branch_id"
    t.integer "weekday"
    t.integer "effective_from_offset"
    t.integer "effective_to_offset"
    t.string "employee_role"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.date "starts_on"
    t.date "ends_on"
    t.bigint "shift_rule_profile_id"
    t.index ["branch_id"], name: "index_shift_template_entries_on_branch_id"
    t.index ["shift_id"], name: "index_shift_template_entries_on_shift_id"
    t.index ["shift_rule_profile_id"], name: "index_shift_template_entries_on_shift_rule_profile_id"
    t.index ["shift_template_id"], name: "index_shift_template_entries_on_shift_template_id"
    t.index ["weekday"], name: "index_shift_template_entries_on_weekday"
  end

  create_table "shift_templates", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.text "description"
    t.boolean "active", default: true, null: false
    t.bigint "created_by_id", null: false
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id", "name"], name: "index_shift_templates_on_business_id_and_name", unique: true
    t.index ["business_id"], name: "index_shift_templates_on_business_id"
    t.index ["created_by_id"], name: "index_shift_templates_on_created_by_id"
  end

  create_table "shifts", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.integer "business_id", null: false
    t.datetime "created_at", null: false
    t.time "end_time"
    t.string "name", null: false
    t.decimal "overtime_rate_multiplier", precision: 4, scale: 2
    t.decimal "required_hours", precision: 4, scale: 2
    t.string "shift_type", null: false
    t.time "start_time"
    t.datetime "updated_at", null: false
    t.integer "max_late_permission_minutes"
    t.integer "max_early_leave_permission_minutes"
    t.index ["business_id", "name"], name: "index_shifts_on_business_id_and_name", unique: true
    t.index ["business_id"], name: "index_shifts_on_business_id"
  end

  create_table "solid_cable_messages", force: :cascade do |t|
    t.binary "channel", null: false
    t.binary "payload", null: false
    t.datetime "created_at", null: false
    t.bigint "channel_hash", null: false
    t.index ["channel"], name: "index_solid_cable_messages_on_channel"
    t.index ["channel_hash"], name: "index_solid_cable_messages_on_channel_hash"
    t.index ["created_at"], name: "index_solid_cable_messages_on_created_at"
  end

  create_table "solid_cache_entries", force: :cascade do |t|
    t.binary "key", null: false
    t.binary "value", null: false
    t.datetime "created_at", null: false
    t.bigint "key_hash", null: false
    t.integer "byte_size", null: false
    t.index ["byte_size"], name: "index_solid_cache_entries_on_byte_size"
    t.index ["key_hash", "byte_size"], name: "index_solid_cache_entries_on_key_hash_and_byte_size"
    t.index ["key_hash"], name: "index_solid_cache_entries_on_key_hash", unique: true
  end

  create_table "solid_queue_blocked_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.string "concurrency_key", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.index ["concurrency_key", "priority", "job_id"], name: "index_solid_queue_blocked_executions_for_release"
    t.index ["expires_at", "concurrency_key"], name: "index_solid_queue_blocked_executions_for_maintenance"
    t.index ["job_id"], name: "index_solid_queue_blocked_executions_on_job_id", unique: true
  end

  create_table "solid_queue_claimed_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.bigint "process_id"
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_claimed_executions_on_job_id", unique: true
    t.index ["process_id", "job_id"], name: "index_solid_queue_claimed_executions_on_process_id_and_job_id"
  end

  create_table "solid_queue_failed_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.text "error"
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_failed_executions_on_job_id", unique: true
  end

  create_table "solid_queue_jobs", force: :cascade do |t|
    t.string "queue_name", null: false
    t.string "class_name", null: false
    t.text "arguments"
    t.integer "priority", default: 0, null: false
    t.string "active_job_id"
    t.datetime "scheduled_at"
    t.datetime "finished_at"
    t.string "concurrency_key"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active_job_id"], name: "index_solid_queue_jobs_on_active_job_id"
    t.index ["class_name"], name: "index_solid_queue_jobs_on_class_name"
    t.index ["finished_at"], name: "index_solid_queue_jobs_on_finished_at"
    t.index ["queue_name", "finished_at"], name: "index_solid_queue_jobs_for_filtering"
    t.index ["scheduled_at", "finished_at"], name: "index_solid_queue_jobs_for_alerting"
  end

  create_table "solid_queue_pauses", force: :cascade do |t|
    t.string "queue_name", null: false
    t.datetime "created_at", null: false
    t.index ["queue_name"], name: "index_solid_queue_pauses_on_queue_name", unique: true
  end

  create_table "solid_queue_processes", force: :cascade do |t|
    t.string "kind", null: false
    t.datetime "last_heartbeat_at", null: false
    t.bigint "supervisor_id"
    t.integer "pid", null: false
    t.string "hostname"
    t.text "metadata"
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.index ["last_heartbeat_at"], name: "index_solid_queue_processes_on_last_heartbeat_at"
    t.index ["name", "supervisor_id"], name: "index_solid_queue_processes_on_name_and_supervisor_id", unique: true
    t.index ["supervisor_id"], name: "index_solid_queue_processes_on_supervisor_id"
  end

  create_table "solid_queue_ready_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_ready_executions_on_job_id", unique: true
    t.index ["priority", "job_id"], name: "index_solid_queue_poll_all"
    t.index ["queue_name", "priority", "job_id"], name: "index_solid_queue_poll_by_queue"
  end

  create_table "solid_queue_recurring_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "task_key", null: false
    t.datetime "run_at", null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_recurring_executions_on_job_id", unique: true
    t.index ["task_key", "run_at"], name: "index_solid_queue_recurring_executions_on_task_key_and_run_at", unique: true
  end

  create_table "solid_queue_recurring_tasks", force: :cascade do |t|
    t.string "key", null: false
    t.string "schedule", null: false
    t.string "command", limit: 2048
    t.string "class_name"
    t.text "arguments"
    t.string "queue_name"
    t.integer "priority", default: 0
    t.boolean "static", default: true, null: false
    t.text "description"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_solid_queue_recurring_tasks_on_key", unique: true
    t.index ["static"], name: "index_solid_queue_recurring_tasks_on_static"
  end

  create_table "solid_queue_scheduled_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.datetime "scheduled_at", null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_scheduled_executions_on_job_id", unique: true
    t.index ["scheduled_at", "priority", "job_id"], name: "index_solid_queue_dispatch_all"
  end

  create_table "solid_queue_semaphores", force: :cascade do |t|
    t.string "key", null: false
    t.integer "value", default: 1, null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at"], name: "index_solid_queue_semaphores_on_expires_at"
    t.index ["key", "value"], name: "index_solid_queue_semaphores_on_key_and_value"
    t.index ["key"], name: "index_solid_queue_semaphores_on_key", unique: true
  end

  create_table "stock_adjustment_items", force: :cascade do |t|
    t.bigint "stock_adjustment_id", null: false
    t.bigint "product_id", null: false
    t.decimal "quantity_difference", precision: 12, scale: 3, null: false
    t.decimal "unit_cost", precision: 16, scale: 8, default: "0.0", null: false
    t.decimal "total_cost", precision: 14, scale: 4, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "packaging_differences"
    t.string "unit_of_measure"
    t.index ["product_id"], name: "index_stock_adjustment_items_on_product_id"
    t.index ["stock_adjustment_id"], name: "index_stock_adjustment_items_on_stock_adjustment_id"
  end

  create_table "stock_adjustments", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "warehouse_id", null: false
    t.bigint "created_by_id"
    t.bigint "voided_by_id"
    t.string "adjustment_number", null: false
    t.date "adjusted_on", null: false
    t.string "reason", null: false
    t.text "notes"
    t.datetime "voided_at"
    t.text "void_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "stock_count_id"
    t.index ["business_id", "adjustment_number"], name: "index_stock_adjustments_on_business_id_and_adjustment_number", unique: true
    t.index ["business_id"], name: "index_stock_adjustments_on_business_id"
    t.index ["created_by_id"], name: "index_stock_adjustments_on_created_by_id"
    t.index ["stock_count_id"], name: "index_stock_adjustments_on_stock_count_id"
    t.index ["stock_count_id"], name: "index_stock_adjustments_one_active_per_stock_count", unique: true, where: "((stock_count_id IS NOT NULL) AND (voided_at IS NULL))"
    t.index ["voided_by_id"], name: "index_stock_adjustments_on_voided_by_id"
    t.index ["warehouse_id"], name: "index_stock_adjustments_on_warehouse_id"
  end

  create_table "stock_count_items", force: :cascade do |t|
    t.bigint "stock_count_id", null: false
    t.bigint "product_id", null: false
    t.decimal "system_quantity", precision: 12, scale: 3, default: "0.0", null: false
    t.decimal "counted_quantity", precision: 12, scale: 3
    t.decimal "difference", precision: 12, scale: 3
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "counted_at"
    t.datetime "baseline_at"
    t.string "quantity_source"
    t.decimal "legacy_counted_quantity", precision: 12, scale: 3
    t.jsonb "counted_breakdown"
    t.jsonb "system_breakdown"
    t.index ["product_id"], name: "index_stock_count_items_on_product_id"
    t.index ["stock_count_id", "product_id"], name: "index_stock_count_items_on_stock_count_id_and_product_id", unique: true
    t.index ["stock_count_id"], name: "index_stock_count_items_on_stock_count_id"
    t.check_constraint "quantity_source IS NULL OR (quantity_source::text = ANY (ARRAY['physical'::character varying::text, 'system'::character varying::text]))", name: "stock_count_items_quantity_source_check"
  end

  create_table "stock_count_submissions", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "stock_count_id", null: false
    t.bigint "stock_count_item_id", null: false
    t.bigint "product_id", null: false
    t.bigint "warehouse_id", null: false
    t.bigint "submitted_by_id", null: false
    t.integer "revision", null: false
    t.string "kind", null: false
    t.string "source", null: false
    t.decimal "counted_quantity", precision: 12, scale: 3, null: false
    t.decimal "system_quantity", precision: 12, scale: 3, null: false
    t.decimal "difference", precision: 12, scale: 3, null: false
    t.bigint "ledger_position"
    t.datetime "submitted_at", null: false
    t.decimal "previous_quantity", precision: 12, scale: 3
    t.string "previous_source"
    t.string "client_request_id"
    t.datetime "created_at", null: false
    t.index ["product_id"], name: "index_stock_count_submissions_on_product_id"
    t.index ["stock_count_id", "client_request_id"], name: "index_stock_count_submissions_on_count_and_request", unique: true, where: "(client_request_id IS NOT NULL)"
    t.index ["stock_count_id"], name: "index_stock_count_submissions_on_stock_count_id"
    t.index ["stock_count_item_id", "revision"], name: "index_stock_count_submissions_on_item_and_revision", unique: true
    t.index ["submitted_by_id"], name: "index_stock_count_submissions_on_submitted_by_id"
    t.check_constraint "difference = (counted_quantity - system_quantity)", name: "stock_count_submissions_difference_check"
    t.check_constraint "kind::text = ANY (ARRAY['count'::character varying::text, 'recount'::character varying::text])", name: "stock_count_submissions_kind_check"
    t.check_constraint "revision > 0 AND counted_quantity >= 0::numeric", name: "stock_count_submissions_values_check"
    t.check_constraint "source::text = ANY (ARRAY['screen'::character varying::text, 'sheet'::character varying::text, 'import'::character varying::text])", name: "stock_count_submissions_source_check"
  end

  create_table "stock_counts", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "warehouse_id", null: false
    t.bigint "created_by_id"
    t.bigint "approved_by_id"
    t.bigint "stock_adjustment_id"
    t.string "count_number", null: false
    t.date "counted_on", null: false
    t.string "status", default: "draft", null: false
    t.text "notes"
    t.datetime "approved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "started_at"
    t.datetime "completed_at"
    t.bigint "completed_by_id"
    t.datetime "cancelled_at"
    t.bigint "cancelled_by_id"
    t.text "cancel_reason"
    t.index ["approved_by_id"], name: "index_stock_counts_on_approved_by_id"
    t.index ["business_id", "count_number"], name: "index_stock_counts_on_business_id_and_count_number", unique: true
    t.index ["business_id"], name: "index_stock_counts_on_business_id"
    t.index ["cancelled_by_id"], name: "index_stock_counts_on_cancelled_by_id"
    t.index ["completed_by_id"], name: "index_stock_counts_on_completed_by_id"
    t.index ["created_by_id"], name: "index_stock_counts_on_created_by_id"
    t.index ["stock_adjustment_id"], name: "index_stock_counts_on_stock_adjustment_id"
    t.index ["warehouse_id"], name: "index_stock_counts_on_warehouse_id"
  end

  create_table "stock_issue_import_batches", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "warehouse_id", null: false
    t.bigint "branch_id"
    t.bigint "created_by_id"
    t.bigint "stock_issue_id", null: false
    t.string "status", default: "draft", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id"], name: "index_stock_issue_import_batches_on_branch_id"
    t.index ["business_id"], name: "index_stock_issue_import_batches_on_business_id"
    t.index ["created_by_id"], name: "index_stock_issue_import_batches_on_created_by_id"
    t.index ["status"], name: "index_stock_issue_import_batches_on_status"
    t.index ["stock_issue_id"], name: "index_stock_issue_import_batches_on_stock_issue_id"
    t.index ["warehouse_id"], name: "index_stock_issue_import_batches_on_warehouse_id"
  end

  create_table "stock_issue_import_rows", force: :cascade do |t|
    t.bigint "batch_id", null: false
    t.bigint "product_id"
    t.integer "row_number", null: false
    t.string "sku"
    t.decimal "quantity", precision: 12, scale: 3
    t.decimal "available_hint", precision: 12, scale: 3
    t.string "status", default: "pending", null: false
    t.string "failure_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "stock_issue_item_id"
    t.index ["batch_id", "status"], name: "index_stock_issue_import_rows_on_batch_id_and_status"
    t.index ["batch_id"], name: "index_stock_issue_import_rows_on_batch_id"
    t.index ["product_id"], name: "index_stock_issue_import_rows_on_product_id"
    t.index ["stock_issue_item_id"], name: "index_stock_issue_import_rows_on_stock_issue_item_id"
  end

  create_table "stock_issue_items", force: :cascade do |t|
    t.bigint "stock_issue_id", null: false
    t.bigint "product_id", null: false
    t.decimal "quantity", precision: 12, scale: 3, null: false
    t.decimal "unit_cost", precision: 16, scale: 8, default: "0.0", null: false
    t.decimal "total_cost", precision: 14, scale: 4, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "entered_quantity", precision: 12, scale: 3
    t.bigint "packaging_level_id"
    t.string "unit_of_measure"
    t.index ["packaging_level_id"], name: "index_stock_issue_items_on_packaging_level_id"
    t.index ["product_id"], name: "index_stock_issue_items_on_product_id"
    t.index ["stock_issue_id"], name: "index_stock_issue_items_on_stock_issue_id"
    t.check_constraint "entered_quantity IS NULL OR entered_quantity > 0::numeric", name: "stock_issue_items_entered_quantity_positive"
  end

  create_table "stock_issues", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "warehouse_id", null: false
    t.bigint "created_by_id"
    t.string "issue_number", null: false
    t.date "issued_on", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "voided_at"
    t.bigint "voided_by_id"
    t.text "void_reason"
    t.bigint "branch_id"
    t.string "status", default: "draft", null: false
    t.bigint "submitted_by_id"
    t.datetime "submitted_at"
    t.bigint "approved_by_id"
    t.datetime "approved_at"
    t.bigint "rejected_by_id"
    t.datetime "rejected_at"
    t.text "rejection_reason"
    t.bigint "issued_by_id"
    t.datetime "issued_at"
    t.bigint "cancelled_by_id"
    t.datetime "cancelled_at"
    t.text "cancellation_reason"
    t.string "workflow", default: "standard", null: false
    t.string "issue_reason"
    t.text "issue_reason_note"
    t.string "warehouse_source", default: "selected", null: false
    t.string "cost_attribution"
    t.text "unallocated_reason"
    t.index ["approved_by_id"], name: "index_stock_issues_on_approved_by_id"
    t.index ["branch_id"], name: "index_stock_issues_on_branch_id"
    t.index ["business_id", "issue_number"], name: "index_stock_issues_on_business_id_and_issue_number", unique: true
    t.index ["business_id"], name: "index_stock_issues_on_business_id"
    t.index ["cancelled_by_id"], name: "index_stock_issues_on_cancelled_by_id"
    t.index ["created_by_id"], name: "index_stock_issues_on_created_by_id"
    t.index ["issued_by_id"], name: "index_stock_issues_on_issued_by_id"
    t.index ["rejected_by_id"], name: "index_stock_issues_on_rejected_by_id"
    t.index ["status"], name: "index_stock_issues_on_status"
    t.index ["submitted_by_id"], name: "index_stock_issues_on_submitted_by_id"
    t.index ["voided_by_id"], name: "index_stock_issues_on_voided_by_id"
    t.index ["warehouse_id"], name: "index_stock_issues_on_warehouse_id"
    t.check_constraint "\nCASE\n    WHEN cost_attribution::text = 'unallocated'::text THEN btrim(COALESCE(unallocated_reason, ''::text)) <> ''::text\n    ELSE unallocated_reason IS NULL\nEND", name: "stock_issues_unallocated_reason"
    t.check_constraint "cost_attribution IS NULL OR (cost_attribution::text = ANY (ARRAY['warehouse_owner'::character varying, 'beneficiary'::character varying, 'unallocated'::character varying]::text[]))", name: "stock_issues_cost_attribution_known"
    t.check_constraint "cost_attribution IS NULL OR (cost_attribution::text = ANY (ARRAY['warehouse_owner'::character varying, 'beneficiary'::character varying]::text[])) AND branch_id IS NOT NULL OR cost_attribution::text = 'unallocated'::text AND branch_id IS NULL", name: "stock_issues_cost_attribution_branch"
    t.check_constraint "issue_reason IS NULL OR (issue_reason::text = ANY (ARRAY['internal_use'::character varying::text, 'damaged'::character varying::text, 'expired'::character varying::text, 'lost'::character varying::text, 'other'::character varying::text]))", name: "stock_issues_issue_reason_check"
    t.check_constraint "issue_reason::text IS DISTINCT FROM 'other'::text OR btrim(COALESCE(issue_reason_note, ''::text)) <> ''::text", name: "stock_issues_other_reason_note_required"
    t.check_constraint "warehouse_source::text = ANY (ARRAY['selected'::character varying::text, 'branch_warehouse'::character varying::text])", name: "stock_issues_warehouse_source_check"
    t.check_constraint "workflow::text <> 'quick_issue'::text OR issue_reason IS NOT NULL", name: "stock_issues_quick_issue_reason_required"
    t.check_constraint "workflow::text = ANY (ARRAY['standard'::character varying::text, 'quick_issue'::character varying::text])", name: "stock_issues_workflow_check"
  end

  create_table "stock_transfer_items", force: :cascade do |t|
    t.bigint "stock_transfer_id", null: false
    t.bigint "product_id", null: false
    t.decimal "quantity", precision: 12, scale: 3, null: false
    t.decimal "unit_cost", precision: 16, scale: 8, default: "0.0", null: false
    t.decimal "total_cost", precision: 14, scale: 4, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "entered_quantity", precision: 12, scale: 3
    t.bigint "packaging_level_id"
    t.string "unit_of_measure"
    t.decimal "requested_quantity", precision: 12, scale: 3
    t.index ["packaging_level_id"], name: "index_stock_transfer_items_on_packaging_level_id"
    t.index ["product_id"], name: "index_stock_transfer_items_on_product_id"
    t.index ["stock_transfer_id"], name: "index_stock_transfer_items_on_stock_transfer_id"
    t.check_constraint "entered_quantity IS NULL OR entered_quantity > 0::numeric", name: "stock_transfer_items_entered_quantity_positive"
    t.check_constraint "requested_quantity IS NULL OR requested_quantity > 0::numeric", name: "stock_transfer_items_requested_quantity_positive"
  end

  create_table "stock_transfer_receipt_lines", force: :cascade do |t|
    t.bigint "stock_transfer_receipt_id", null: false
    t.bigint "stock_transfer_item_id", null: false
    t.decimal "quantity", precision: 12, scale: 3, null: false
    t.datetime "created_at", null: false
    t.index ["stock_transfer_item_id"], name: "index_stock_transfer_receipt_lines_on_stock_transfer_item_id"
    t.index ["stock_transfer_receipt_id", "stock_transfer_item_id"], name: "index_receipt_lines_one_per_item", unique: true
    t.index ["stock_transfer_receipt_id"], name: "idx_on_stock_transfer_receipt_id_5f89d66fcd"
    t.check_constraint "quantity > 0::numeric", name: "stock_transfer_receipt_lines_quantity_positive"
  end

  create_table "stock_transfer_receipts", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "stock_transfer_id", null: false
    t.bigint "received_by_id", null: false
    t.datetime "received_at", null: false
    t.date "received_on", null: false
    t.boolean "closes_with_shortfall", default: false, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.index ["business_id"], name: "index_stock_transfer_receipts_on_business_id"
    t.index ["received_by_id"], name: "index_stock_transfer_receipts_on_received_by_id"
    t.index ["stock_transfer_id"], name: "index_stock_transfer_receipts_on_stock_transfer_id"
  end

  create_table "stock_transfer_resolutions", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "stock_transfer_id", null: false
    t.bigint "stock_transfer_item_id", null: false
    t.bigint "resolved_by_id", null: false
    t.string "kind", null: false
    t.decimal "quantity", precision: 12, scale: 3, null: false
    t.text "reason", null: false
    t.datetime "resolved_at", null: false
    t.date "resolved_on", null: false
    t.datetime "created_at", null: false
    t.index ["business_id"], name: "index_stock_transfer_resolutions_on_business_id"
    t.index ["resolved_by_id"], name: "index_stock_transfer_resolutions_on_resolved_by_id"
    t.index ["stock_transfer_id"], name: "index_stock_transfer_resolutions_on_stock_transfer_id"
    t.index ["stock_transfer_item_id"], name: "index_stock_transfer_resolutions_on_stock_transfer_item_id"
    t.check_constraint "btrim(reason) <> ''::text", name: "stock_transfer_resolutions_reason_present"
    t.check_constraint "kind::text = ANY (ARRAY['return_to_source'::character varying::text, 'write_off'::character varying::text])", name: "stock_transfer_resolutions_kind_valid"
    t.check_constraint "quantity > 0::numeric", name: "stock_transfer_resolutions_quantity_positive"
  end

  create_table "stock_transfers", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "source_warehouse_id", null: false
    t.bigint "destination_warehouse_id", null: false
    t.bigint "created_by_id"
    t.string "transfer_number", null: false
    t.date "transferred_on", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "voided_at"
    t.bigint "voided_by_id"
    t.text "void_reason"
    t.string "status", default: "draft", null: false
    t.datetime "submitted_at"
    t.bigint "submitted_by_id"
    t.datetime "approved_at"
    t.bigint "approved_by_id"
    t.datetime "rejected_at"
    t.bigint "rejected_by_id"
    t.text "rejection_reason"
    t.datetime "cancelled_at"
    t.bigint "cancelled_by_id"
    t.text "cancellation_reason"
    t.string "posting_mode", default: "direct", null: false
    t.datetime "dispatched_at"
    t.bigint "dispatched_by_id"
    t.date "dispatched_on"
    t.datetime "received_at"
    t.index ["approved_by_id"], name: "index_stock_transfers_on_approved_by_id"
    t.index ["business_id", "posting_mode", "status"], name: "index_stock_transfers_on_business_mode_status"
    t.index ["business_id", "status"], name: "index_stock_transfers_on_business_id_and_status"
    t.index ["business_id", "transfer_number"], name: "index_stock_transfers_on_business_id_and_transfer_number", unique: true
    t.index ["business_id"], name: "index_stock_transfers_on_business_id"
    t.index ["cancelled_by_id"], name: "index_stock_transfers_on_cancelled_by_id"
    t.index ["created_by_id"], name: "index_stock_transfers_on_created_by_id"
    t.index ["destination_warehouse_id"], name: "index_stock_transfers_on_destination_warehouse_id"
    t.index ["dispatched_by_id"], name: "index_stock_transfers_on_dispatched_by_id"
    t.index ["rejected_by_id"], name: "index_stock_transfers_on_rejected_by_id"
    t.index ["source_warehouse_id"], name: "index_stock_transfers_on_source_warehouse_id"
    t.index ["submitted_by_id"], name: "index_stock_transfers_on_submitted_by_id"
    t.index ["voided_by_id"], name: "index_stock_transfers_on_voided_by_id"
    t.check_constraint "(status::text <> ALL (ARRAY['in_transit'::character varying::text, 'discrepancy'::character varying::text, 'received'::character varying::text])) OR dispatched_at IS NOT NULL AND dispatched_by_id IS NOT NULL AND dispatched_on IS NOT NULL", name: "stock_transfers_dispatch_recorded"
    t.check_constraint "posting_mode::text = 'direct'::text AND (status::text = ANY (ARRAY['draft'::character varying::text, 'pending_approval'::character varying::text, 'approved'::character varying::text, 'rejected'::character varying::text, 'cancelled'::character varying::text])) OR posting_mode::text = 'via_transit'::text AND (status::text = ANY (ARRAY['draft'::character varying::text, 'pending_approval'::character varying::text, 'awaiting_dispatch'::character varying::text, 'in_transit'::character varying::text, 'discrepancy'::character varying::text, 'received'::character varying::text, 'rejected'::character varying::text, 'cancelled'::character varying::text]))", name: "stock_transfers_status_matches_posting_mode"
    t.check_constraint "posting_mode::text = ANY (ARRAY['direct'::character varying::text, 'via_transit'::character varying::text])", name: "stock_transfers_posting_mode_valid"
    t.check_constraint "status::text <> 'cancelled'::text OR cancellation_reason IS NOT NULL AND btrim(cancellation_reason) <> ''::text", name: "stock_transfers_cancellation_reason_required"
    t.check_constraint "status::text <> 'received'::text OR received_at IS NOT NULL", name: "stock_transfers_receipt_recorded"
    t.check_constraint "status::text <> 'rejected'::text OR rejection_reason IS NOT NULL AND btrim(rejection_reason) <> ''::text", name: "stock_transfers_rejection_reason_required"
    t.check_constraint "status::text = ANY (ARRAY['draft'::character varying::text, 'pending_approval'::character varying::text, 'approved'::character varying::text, 'rejected'::character varying::text, 'cancelled'::character varying::text, 'awaiting_dispatch'::character varying::text, 'in_transit'::character varying::text, 'discrepancy'::character varying::text, 'received'::character varying::text])", name: "stock_transfers_status_valid"
  end

  create_table "suppliers", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.string "primary_mobile"
    t.string "secondary_mobile"
    t.decimal "latitude", precision: 10, scale: 6
    t.decimal "longitude", precision: 10, scale: 6
    t.text "address"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id", "name"], name: "index_suppliers_on_business_id_and_name"
    t.index ["business_id"], name: "index_suppliers_on_business_id"
  end

  create_table "till_deposits", force: :cascade do |t|
    t.bigint "payment_method_id", null: false
    t.bigint "deposited_by_id", null: false
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.datetime "deposited_at", null: false
    t.string "reference"
    t.text "notes"
    t.datetime "voided_at"
    t.bigint "voided_by_id"
    t.string "void_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "daily_reconciliation_id", null: false
    t.string "idempotency_key"
    t.datetime "ignored_at"
    t.bigint "ignored_by_id"
    t.text "ignore_reason"
    t.index ["daily_reconciliation_id"], name: "index_till_deposits_on_dr_id"
    t.index ["deposited_by_id"], name: "index_till_deposits_on_deposited_by_id"
    t.index ["idempotency_key"], name: "index_till_deposits_on_idempotency_key", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["ignored_by_id"], name: "index_till_deposits_on_ignored_by_id"
    t.index ["payment_method_id"], name: "index_till_deposits_on_payment_method_id"
    t.index ["voided_by_id"], name: "index_till_deposits_on_voided_by_id"
  end

  create_table "till_handover_amounts", force: :cascade do |t|
    t.bigint "till_handover_id", null: false
    t.bigint "payment_method_id", null: false
    t.string "payment_method_name", null: false
    t.decimal "collected_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "refund_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "kind", default: "operational", null: false
    t.index ["payment_method_id"], name: "index_till_handover_amounts_on_payment_method_id"
    t.index ["till_handover_id", "payment_method_id", "kind"], name: "idx_till_handover_amounts_unique_method_kind", unique: true
    t.index ["till_handover_id"], name: "index_till_handover_amounts_on_till_handover_id"
  end

  create_table "till_handovers", force: :cascade do |t|
    t.bigint "from_user_id", null: false
    t.bigint "to_user_id"
    t.datetime "accepted_at"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "float_amount", precision: 12, scale: 2
    t.text "from_notes"
    t.text "accepted_notes"
    t.date "fresha_date"
    t.boolean "self_deposit", default: false, null: false
    t.bigint "daily_reconciliation_id", null: false
    t.datetime "cancelled_at"
    t.bigint "cancelled_by_id"
    t.datetime "reversed_at"
    t.bigint "reversed_by_id"
    t.bigint "reversal_of_handover_id"
    t.text "reversal_reason"
    t.boolean "opening_float_declaration", default: false, null: false
    t.datetime "superseded_at"
    t.bigint "superseded_by_id"
    t.text "correction_reason"
    t.bigint "corrects_handover_id"
    t.datetime "rejected_at"
    t.bigint "rejected_by_id"
    t.text "rejection_reason"
    t.text "cancellation_reason"
    t.index ["cancelled_by_id"], name: "index_till_handovers_on_cancelled_by_id"
    t.index ["corrects_handover_id"], name: "index_till_handovers_on_corrects_handover_id"
    t.index ["daily_reconciliation_id"], name: "index_till_handovers_on_dr_id"
    t.index ["rejected_by_id"], name: "index_till_handovers_on_rejected_by_id"
    t.index ["reversal_of_handover_id"], name: "idx_till_handovers_one_reversal_per_original", unique: true, where: "(reversal_of_handover_id IS NOT NULL)"
    t.index ["reversal_of_handover_id"], name: "index_till_handovers_on_reversal_of_handover_id"
    t.index ["reversed_by_id"], name: "index_till_handovers_on_reversed_by_id"
    t.index ["superseded_by_id"], name: "index_till_handovers_on_superseded_by_id"
  end

  create_table "till_refunds", force: :cascade do |t|
    t.bigint "daily_reconciliation_id", null: false
    t.bigint "payment_method_id", null: false
    t.bigint "processed_by_id", null: false
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.datetime "refunded_at", null: false
    t.text "notes"
    t.string "idempotency_key"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["daily_reconciliation_id"], name: "index_till_refunds_on_dr_id"
    t.index ["idempotency_key"], name: "index_till_refunds_on_idempotency_key", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["payment_method_id"], name: "index_till_refunds_on_payment_method_id"
    t.index ["processed_by_id"], name: "index_till_refunds_on_processed_by_id"
  end

  create_table "till_session_amounts", force: :cascade do |t|
    t.bigint "payment_method_id", null: false
    t.string "payment_method_name", null: false
    t.decimal "collected_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "refund_amount", precision: 12, scale: 2, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "daily_reconciliation_id", null: false
    t.index ["daily_reconciliation_id", "payment_method_id"], name: "idx_till_session_amounts_unique_dr_pm", unique: true
    t.index ["daily_reconciliation_id"], name: "index_till_session_amounts_on_daily_reconciliation_id"
    t.index ["payment_method_id"], name: "index_till_session_amounts_on_payment_method_id"
  end

  create_table "till_sessions", force: :cascade do |t|
    t.bigint "current_holder_id"
    t.bigint "depositor_id"
    t.bigint "closed_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "daily_reconciliation_id", null: false
    t.index ["closed_by_id"], name: "index_till_sessions_on_closed_by_id"
    t.index ["current_holder_id"], name: "index_till_sessions_on_current_holder_id"
    t.index ["daily_reconciliation_id"], name: "idx_till_sessions_unique_dr", unique: true
    t.index ["depositor_id"], name: "index_till_sessions_on_depositor_id"
  end

  create_table "towel_adjustments", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "towel_type_id", null: false
    t.bigint "branch_id", null: false
    t.bigint "created_by_id"
    t.string "status", null: false
    t.decimal "original_quantity", precision: 12, scale: 3, null: false
    t.decimal "adjustment_quantity", precision: 12, scale: 3, null: false
    t.text "reason", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "adjustment_type", default: "correction", null: false
    t.index ["branch_id"], name: "index_towel_adjustments_on_branch_id"
    t.index ["business_id"], name: "index_towel_adjustments_on_business_id"
    t.index ["created_by_id"], name: "index_towel_adjustments_on_created_by_id"
    t.index ["towel_type_id"], name: "index_towel_adjustments_on_towel_type_id"
  end

  create_table "towel_ledger_entries", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "towel_type_id", null: false
    t.bigint "branch_id", null: false
    t.bigint "created_by_id"
    t.string "source_type"
    t.bigint "source_id"
    t.string "direction", null: false
    t.string "status", null: false
    t.string "reason", null: false
    t.decimal "quantity", precision: 12, scale: 3, null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id", "status"], name: "index_towel_ledger_entries_on_branch_id_and_status"
    t.index ["branch_id"], name: "index_towel_ledger_entries_on_branch_id"
    t.index ["business_id", "occurred_at"], name: "index_towel_ledger_entries_on_business_id_and_occurred_at"
    t.index ["business_id"], name: "index_towel_ledger_entries_on_business_id"
    t.index ["created_by_id"], name: "index_towel_ledger_entries_on_created_by_id"
    t.index ["source_type", "source_id"], name: "index_towel_ledger_entries_on_source"
    t.index ["towel_type_id", "branch_id", "status"], name: "index_towel_ledger_on_type_branch_status"
    t.index ["towel_type_id"], name: "index_towel_ledger_entries_on_towel_type_id"
  end

  create_table "towel_transfer_items", force: :cascade do |t|
    t.bigint "towel_transfer_id", null: false
    t.bigint "towel_type_id", null: false
    t.decimal "declared_quantity", precision: 12, scale: 3, null: false
    t.decimal "confirmed_quantity", precision: 12, scale: 3
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["towel_transfer_id", "towel_type_id"], name: "index_towel_transfer_items_on_transfer_and_type", unique: true
    t.index ["towel_transfer_id"], name: "index_towel_transfer_items_on_towel_transfer_id"
    t.index ["towel_type_id"], name: "index_towel_transfer_items_on_towel_type_id"
  end

  create_table "towel_transfers", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "source_branch_id", null: false
    t.bigint "destination_branch_id", null: false
    t.string "status", default: "draft", null: false
    t.string "towel_status", null: false
    t.bigint "created_by_id"
    t.bigint "dispatched_by_id"
    t.bigint "received_by_id"
    t.bigint "cancelled_by_id"
    t.datetime "dispatched_at"
    t.datetime "received_at"
    t.datetime "cancelled_at"
    t.text "cancellation_reason"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id", "status"], name: "index_towel_transfers_on_business_id_and_status"
    t.index ["business_id"], name: "index_towel_transfers_on_business_id"
    t.index ["cancelled_by_id"], name: "index_towel_transfers_on_cancelled_by_id"
    t.index ["created_by_id"], name: "index_towel_transfers_on_created_by_id"
    t.index ["destination_branch_id"], name: "index_towel_transfers_on_destination_branch_id"
    t.index ["dispatched_by_id"], name: "index_towel_transfers_on_dispatched_by_id"
    t.index ["received_by_id"], name: "index_towel_transfers_on_received_by_id"
    t.index ["source_branch_id"], name: "index_towel_transfers_on_source_branch_id"
    t.index ["status"], name: "index_towel_transfers_on_status"
  end

  create_table "towel_types", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["business_id", "name"], name: "index_towel_types_on_business_id_and_name", unique: true
    t.index ["business_id"], name: "index_towel_types_on_business_id"
  end

  create_table "user_audit_logs", force: :cascade do |t|
    t.bigint "actor_id", null: false
    t.bigint "target_user_id", null: false
    t.string "action", null: false
    t.string "ip_address"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["action"], name: "index_user_audit_logs_on_action"
    t.index ["actor_id"], name: "index_user_audit_logs_on_actor_id"
    t.index ["created_at"], name: "index_user_audit_logs_on_created_at"
    t.index ["target_user_id"], name: "index_user_audit_logs_on_target_user_id"
  end

  create_table "user_phone_session_generation_events", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "generation_before", null: false
    t.bigint "generation_after", null: false
    t.string "cause", null: false
    t.integer "revoked_count", null: false
    t.datetime "created_at", null: false
    t.index ["user_id", "created_at"], name: "index_user_phone_session_generation_events_on_user_and_created"
    t.check_constraint "cause::text = ANY (ARRAY['phone_number_changed'::character varying, 'phone_number_removed'::character varying, 'phone_trust_lost'::character varying, 'phone_trust_gained'::character varying]::text[])", name: "user_phone_session_generation_events_cause_check"
    t.check_constraint "generation_after = (generation_before + 1)", name: "user_phone_session_generation_events_step"
    t.check_constraint "revoked_count >= 0", name: "user_phone_session_generation_events_revoked_count_check"
  end

  create_table "users", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.integer "business_id"
    t.datetime "created_at", null: false
    t.string "email"
    t.string "employee_code"
    t.string "encrypted_password", default: "", null: false
    t.string "first_name"
    t.date "identity_card_expiry_date"
    t.string "identity_card_number"
    t.string "last_name"
    t.string "phone_number"
    t.string "preferred_locale"
    t.datetime "remember_created_at"
    t.datetime "reset_password_sent_at"
    t.string "reset_password_token"
    t.datetime "updated_at", null: false
    t.boolean "allow_mobile_attendance", default: true, null: false
    t.boolean "allow_biometric_attendance", default: true, null: false
    t.string "emergency_contact_name"
    t.string "emergency_contact_phone"
    t.string "emergency_contact_relationship"
    t.integer "permission_role_id"
    t.string "job_title"
    t.string "department"
    t.date "hire_date"
    t.string "employment_type"
    t.jsonb "notification_preferences", default: {}, null: false
    t.bigint "department_id"
    t.text "admin_notes"
    t.date "date_of_birth"
    t.text "address"
    t.boolean "requires_shift_assignment", default: true, null: false
    t.date "employment_ended_on"
    t.string "phone_number_status"
    t.string "email_status"
    t.datetime "phone_number_verified_at"
    t.datetime "email_verified_at"
    t.bigint "phone_session_generation", default: 1, null: false
    t.datetime "activated_at"
    t.index "business_id, lower((employee_code)::text)", name: "index_users_on_business_id_and_lower_employee_code", unique: true, where: "((employee_code IS NOT NULL) AND ((employee_code)::text <> ''::text))"
    t.index ["business_id", "department"], name: "index_users_on_business_id_and_department"
    t.index ["business_id"], name: "index_users_on_business_id"
    t.index ["department_id"], name: "index_users_on_department_id"
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["id", "business_id"], name: "index_users_on_id_and_business_id", unique: true
    t.index ["identity_card_number"], name: "index_users_on_identity_card_number", unique: true
    t.index ["permission_role_id"], name: "index_users_on_permission_role_id"
    t.index ["phone_number"], name: "index_users_on_phone_number", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
    t.check_constraint "email_status IS NULL OR (email_status::text = ANY (ARRAY['legacy'::character varying, 'unverified'::character varying, 'verified'::character varying]::text[]))", name: "users_email_status_check"
    t.check_constraint "phone_number_status IS NULL OR (phone_number_status::text = ANY (ARRAY['legacy'::character varying, 'unverified'::character varying, 'verified'::character varying]::text[]))", name: "users_phone_number_status_check"
    t.check_constraint "phone_session_generation >= 1", name: "users_phone_session_generation_positive"
  end

  create_table "verification_challenges", force: :cascade do |t|
    t.uuid "public_id", null: false
    t.string "purpose", null: false
    t.string "channel", null: false
    t.string "destination_digest", null: false
    t.string "supersede_key_digest", null: false
    t.text "destination"
    t.string "destination_hint", null: false
    t.string "subject_type"
    t.bigint "subject_id"
    t.bigint "business_id"
    t.string "locale", default: "en", null: false
    t.string "code_digest"
    t.datetime "code_issued_at"
    t.datetime "code_expires_at"
    t.integer "attempts_count", default: 0, null: false
    t.integer "resends_count", default: 0, null: false
    t.datetime "last_sent_at", null: false
    t.string "status", default: "pending", null: false
    t.string "cancel_reason"
    t.boolean "decoy", default: false, null: false
    t.datetime "verified_at"
    t.datetime "consumed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "delivery_channel"
    t.string "delivery_state"
    t.bigint "last_delivery_id"
    t.datetime "fallback_at"
    t.string "fallback_reason"
    t.integer "deliveries_count", default: 0, null: false
    t.bigint "feature_generation"
    t.bigint "business_generation"
    t.bigint "user_generation"
    t.index ["business_id"], name: "index_verification_challenges_on_business_id"
    t.index ["created_at"], name: "index_verification_challenges_on_created_at"
    t.index ["last_delivery_id"], name: "index_verification_challenges_on_last_delivery_id", unique: true, where: "(last_delivery_id IS NOT NULL)"
    t.index ["public_id"], name: "index_verification_challenges_on_public_id", unique: true
    t.index ["purpose", "destination_digest"], name: "index_verification_challenges_one_pending_per_destination", unique: true, where: "((status)::text = 'pending'::text)"
    t.index ["purpose", "supersede_key_digest"], name: "index_verification_challenges_one_pending_per_supersede_key", unique: true, where: "((status)::text = 'pending'::text)"
    t.index ["status", "created_at"], name: "index_verification_challenges_on_status_and_created_at"
    t.index ["subject_type", "subject_id", "status"], name: "index_verification_challenges_on_subject_and_status"
    t.check_constraint "COALESCE(feature_generation, 1::bigint) >= 1 AND COALESCE(business_generation, 1::bigint) >= 1 AND COALESCE(user_generation, 1::bigint) >= 1", name: "verification_challenges_generations_positive"
    t.check_constraint "attempts_count >= 0 AND attempts_count <= 5", name: "verification_challenges_attempts_check"
    t.check_constraint "channel::text = ANY (ARRAY['sms'::character varying, 'whatsapp'::character varying, 'email'::character varying]::text[])", name: "verification_challenges_channel_check"
    t.check_constraint "decoy = false OR destination IS NULL AND subject_id IS NULL", name: "verification_challenges_decoy_check"
    t.check_constraint "deliveries_count >= 0", name: "verification_challenges_deliveries_count_check"
    t.check_constraint "delivery_channel IS NULL OR (delivery_channel::text = ANY (ARRAY['sms'::character varying, 'whatsapp'::character varying, 'email'::character varying]::text[]))", name: "verification_challenges_delivery_channel_check"
    t.check_constraint "delivery_state IS NULL OR (delivery_state::text = ANY (ARRAY['queued'::character varying, 'submitted'::character varying, 'delivered'::character varying, 'failed'::character varying]::text[]))", name: "verification_challenges_delivery_state_check"
    t.check_constraint "\nCASE\n    WHEN purpose::text = 'sign_in'::text AND (channel::text = ANY (ARRAY['sms'::character varying, 'whatsapp'::character varying]::text[])) AND NOT decoy THEN num_nonnulls(feature_generation, business_generation, user_generation) = 3 OR num_nonnulls(feature_generation, business_generation, user_generation) = 0 AND subject_id IS NULL AND subject_type IS NULL AND business_id IS NULL\n    ELSE num_nonnulls(feature_generation, business_generation, user_generation) = 0\nEND", name: "verification_challenges_phone_sign_in_generations"
    t.check_constraint "purpose::text = ANY (ARRAY['account_activation'::character varying, 'password_recovery'::character varying, 'contact_verification'::character varying, 'contact_change'::character varying, 'registration'::character varying, 'sign_in'::character varying]::text[])", name: "verification_challenges_purpose_check"
    t.check_constraint "resends_count >= 0 AND resends_count <= 3", name: "verification_challenges_resends_check"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying, 'verified'::character varying, 'consumed'::character varying, 'expired'::character varying, 'locked'::character varying, 'cancelled'::character varying]::text[])", name: "verification_challenges_status_check"
  end

  create_table "warehouse_assignments", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "warehouse_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "warehouse_id"], name: "index_warehouse_assignments_on_user_id_and_warehouse_id", unique: true
    t.index ["user_id"], name: "index_warehouse_assignments_on_user_id"
    t.index ["warehouse_id"], name: "index_warehouse_assignments_on_warehouse_id"
  end

  create_table "warehouse_branch_supplies", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.bigint "warehouse_id", null: false
    t.bigint "branch_id", null: false
    t.boolean "active", default: true, null: false
    t.bigint "created_by_id"
    t.bigint "updated_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["branch_id"], name: "index_warehouse_branch_supplies_on_branch_id", unique: true
    t.index ["business_id"], name: "index_warehouse_branch_supplies_on_business_id"
    t.index ["created_by_id"], name: "index_warehouse_branch_supplies_on_created_by_id"
    t.index ["updated_by_id"], name: "index_warehouse_branch_supplies_on_updated_by_id"
    t.index ["warehouse_id"], name: "index_warehouse_branch_supplies_on_warehouse_id"
  end

  create_table "warehouses", force: :cascade do |t|
    t.bigint "business_id", null: false
    t.string "name", null: false
    t.text "description"
    t.string "status", default: "active", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "kind"
    t.bigint "branch_id"
    t.bigint "associated_branch_id"
    t.index ["associated_branch_id"], name: "index_warehouses_one_per_associated_branch", unique: true, where: "(associated_branch_id IS NOT NULL)"
    t.index ["branch_id"], name: "index_warehouses_one_per_branch", unique: true, where: "(branch_id IS NOT NULL)"
    t.index ["business_id", "name"], name: "index_warehouses_on_business_id_and_name"
    t.index ["business_id"], name: "index_warehouses_on_business_id"
    t.index ["business_id"], name: "index_warehouses_one_transit_per_business", unique: true, where: "((kind)::text = 'transit'::text)"
    t.check_constraint "(NOT kind::text IS DISTINCT FROM 'branch'::text) = (branch_id IS NOT NULL)", name: "warehouses_branch_only_for_branch_kind"
    t.check_constraint "kind IS NULL OR (kind::text = ANY (ARRAY['central'::character varying::text, 'branch'::character varying::text, 'transit'::character varying::text]))", name: "warehouses_kind_known"
    t.check_constraint "kind::text IS DISTINCT FROM 'branch'::text OR associated_branch_id IS NULL OR associated_branch_id = branch_id", name: "warehouses_owned_associated_only_with_owner"
    t.check_constraint "kind::text IS DISTINCT FROM 'transit'::text OR associated_branch_id IS NULL", name: "warehouses_transit_never_associated"
    t.check_constraint "kind::text IS DISTINCT FROM 'transit'::text OR status::text = 'active'::text", name: "warehouses_transit_always_active"
  end

  add_foreign_key "account_invitations", "businesses"
  add_foreign_key "account_invitations", "users"
  add_foreign_key "account_invitations", "users", column: "created_by_id"
  add_foreign_key "account_invitations", "users", column: "revoked_by_id"
  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "advances", "employee_requests"
  add_foreign_key "advances", "users"
  add_foreign_key "api_access_tokens", "api_sessions", on_delete: :cascade
  add_foreign_key "api_access_tokens", "businesses"
  add_foreign_key "api_refresh_tokens", "api_refresh_tokens", column: "replaced_by_id"
  add_foreign_key "api_refresh_tokens", "api_sessions", on_delete: :cascade
  add_foreign_key "api_refresh_tokens", "businesses"
  add_foreign_key "api_sessions", "businesses"
  add_foreign_key "api_sessions", "users", column: "revoked_by_id", on_delete: :nullify
  add_foreign_key "api_sessions", "users", on_delete: :cascade
  add_foreign_key "attendance_adjustments", "attendance_records"
  add_foreign_key "attendance_adjustments", "users", column: "adjusted_by_id"
  add_foreign_key "attendance_import_logs", "businesses"
  add_foreign_key "attendance_import_logs", "users", column: "imported_by_id"
  add_foreign_key "attendance_records", "branches"
  add_foreign_key "attendance_records", "shift_assignments"
  add_foreign_key "attendance_records", "users"
  add_foreign_key "attendance_records", "users", column: "deleted_by_id"
  add_foreign_key "audit_logs", "businesses"
  add_foreign_key "audit_logs", "users", column: "actor_id"
  add_foreign_key "balance_requests", "branches"
  add_foreign_key "balance_requests", "businesses"
  add_foreign_key "balance_requests", "users", column: "approved_by_id"
  add_foreign_key "balance_requests", "users", column: "cancelled_by_id"
  add_foreign_key "balance_requests", "users", column: "created_by_id"
  add_foreign_key "balance_requests", "users", column: "paid_by_id"
  add_foreign_key "bank_disputes", "branches"
  add_foreign_key "bank_disputes", "businesses"
  add_foreign_key "bank_disputes", "daily_reconciliations"
  add_foreign_key "bank_disputes", "till_deposits"
  add_foreign_key "bank_disputes", "users", column: "opened_by_id"
  add_foreign_key "bank_statement_transactions", "bank_statements"
  add_foreign_key "bank_statement_transactions", "businesses"
  add_foreign_key "bank_statements", "branches"
  add_foreign_key "bank_statements", "businesses"
  add_foreign_key "bank_statements", "users", column: "deleted_by_id"
  add_foreign_key "bank_statements", "users", column: "imported_by_id"
  add_foreign_key "biometric_devices", "branches"
  add_foreign_key "biometric_devices", "businesses"
  add_foreign_key "biometric_punch_logs", "attendance_records"
  add_foreign_key "biometric_punch_logs", "biometric_devices"
  add_foreign_key "biometric_punch_logs", "branches"
  add_foreign_key "biometric_punch_logs", "businesses"
  add_foreign_key "biometric_punch_logs", "users", column: "employee_id"
  add_foreign_key "branch_revenues", "branches"
  add_foreign_key "branch_revenues", "businesses"
  add_foreign_key "branch_revenues", "users", column: "created_by_id"
  add_foreign_key "branches", "businesses"
  add_foreign_key "brands", "businesses"
  add_foreign_key "business_registration_links", "branches"
  add_foreign_key "business_registration_links", "businesses"
  add_foreign_key "business_registration_links", "users", column: "created_by_id"
  add_foreign_key "business_registration_links", "users", column: "revoked_by_id"
  add_foreign_key "businesses", "users", column: "owner_id"
  add_foreign_key "custody_accounts", "branches"
  add_foreign_key "custody_accounts", "businesses"
  add_foreign_key "custody_accounts", "users"
  add_foreign_key "custody_transactions", "businesses"
  add_foreign_key "custody_transactions", "custody_accounts"
  add_foreign_key "custody_transactions", "custody_transactions", column: "transfer_counterparty_id"
  add_foreign_key "custody_transactions", "expenses"
  add_foreign_key "custody_transactions", "financial_settlements"
  add_foreign_key "custody_transactions", "users", column: "approved_by_id"
  add_foreign_key "custody_transactions", "users", column: "created_by_id"
  add_foreign_key "custody_transactions", "users", column: "voided_by_id"
  add_foreign_key "daily_reconciliations", "branches"
  add_foreign_key "daily_reconciliations", "businesses"
  add_foreign_key "daily_reconciliations", "till_handovers", column: "opening_float_source_handover_id"
  add_foreign_key "daily_reconciliations", "users", column: "verified_by_id"
  add_foreign_key "departments", "businesses"
  add_foreign_key "deposit_matches", "bank_statement_transactions"
  add_foreign_key "deposit_matches", "till_deposits"
  add_foreign_key "deposit_matches", "users", column: "matched_by_id"
  add_foreign_key "deposit_responsibility_transfers", "daily_reconciliations"
  add_foreign_key "deposit_responsibility_transfers", "users", column: "accepted_by_id"
  add_foreign_key "deposit_responsibility_transfers", "users", column: "cancelled_by_id"
  add_foreign_key "deposit_responsibility_transfers", "users", column: "from_user_id"
  add_foreign_key "deposit_responsibility_transfers", "users", column: "initiated_by_id"
  add_foreign_key "deposit_responsibility_transfers", "users", column: "rejected_by_id"
  add_foreign_key "deposit_responsibility_transfers", "users", column: "to_user_id"
  add_foreign_key "durable_audit_receipts", "audit_logs"
  add_foreign_key "employee_attendance_requirements", "businesses"
  add_foreign_key "employee_attendance_requirements", "users", column: "changed_by_id"
  add_foreign_key "employee_attendance_requirements", "users", on_delete: :restrict
  add_foreign_key "employee_data_request_events", "employee_data_request_revisions", column: "revision_id"
  add_foreign_key "employee_data_request_events", "employee_data_requests"
  add_foreign_key "employee_data_request_events", "users", column: "actor_id"
  add_foreign_key "employee_data_request_revisions", "employee_data_requests"
  add_foreign_key "employee_data_request_revisions", "users", column: "submitted_by_id"
  add_foreign_key "employee_data_requests", "businesses"
  add_foreign_key "employee_data_requests", "users", column: "employee_id"
  add_foreign_key "employee_data_requests", "users", column: "reviewed_by_id"
  add_foreign_key "employee_data_requests", "users", column: "submitted_by_id"
  add_foreign_key "employee_insurance_profiles", "businesses"
  add_foreign_key "employee_insurance_profiles", "users"
  add_foreign_key "employee_insurance_profiles", "users", column: "created_by_id"
  add_foreign_key "employee_obligations", "businesses"
  add_foreign_key "employee_obligations", "users"
  add_foreign_key "employee_obligations", "users", column: "created_by_id"
  add_foreign_key "employee_reconciliation_summaries", "daily_reconciliations"
  add_foreign_key "employee_reconciliation_summaries", "users"
  add_foreign_key "employee_reconciliation_summary_amounts", "employee_reconciliation_summaries"
  add_foreign_key "employee_reconciliation_summary_amounts", "payment_methods"
  add_foreign_key "employee_requests", "users"
  add_foreign_key "employee_requests", "users", column: "cancelled_by_id"
  add_foreign_key "employee_requests", "users", column: "reviewed_by_id"
  add_foreign_key "employee_requests", "users", column: "submitted_by_id"
  add_foreign_key "evaluation_criteria", "evaluation_templates"
  add_foreign_key "evaluation_templates", "businesses"
  add_foreign_key "evaluation_templates", "departments"
  add_foreign_key "expense_allocations", "branches"
  add_foreign_key "expense_allocations", "expenses"
  add_foreign_key "expense_categories", "businesses"
  add_foreign_key "expense_taggings", "expense_tags"
  add_foreign_key "expense_taggings", "expenses"
  add_foreign_key "expense_tags", "businesses"
  add_foreign_key "expense_types", "businesses"
  add_foreign_key "expense_types", "expense_categories"
  add_foreign_key "expenses", "branches"
  add_foreign_key "expenses", "businesses"
  add_foreign_key "expenses", "expense_categories"
  add_foreign_key "expenses", "expense_types"
  add_foreign_key "expenses", "payroll_periods", column: "source_payroll_period_id"
  add_foreign_key "expenses", "pos_imports", column: "source_pos_import_id"
  add_foreign_key "expenses", "recurring_expenses", column: "source_recurring_expense_id"
  add_foreign_key "expenses", "users", column: "approved_by_id"
  add_foreign_key "expenses", "users", column: "cancelled_by_id"
  add_foreign_key "expenses", "users", column: "created_by_id"
  add_foreign_key "expenses", "users", column: "voided_by_id"
  add_foreign_key "external_identities", "businesses"
  add_foreign_key "external_identities", "users", column: "unlinked_by_id", on_delete: :nullify
  add_foreign_key "external_identities", "users", column: ["user_id", "business_id"], primary_key: ["id", "business_id"], name: "fk_external_identities_user_same_business", on_delete: :cascade
  add_foreign_key "financial_adjustments", "businesses"
  add_foreign_key "financial_adjustments", "users", column: "actor_id"
  add_foreign_key "financial_adjustments", "users", column: "approved_by_id"
  add_foreign_key "financial_settlements", "financial_settlements", column: "reverses_settlement_id"
  add_foreign_key "financial_settlements", "users", column: "created_by_id"
  add_foreign_key "goods_receipt_items", "goods_receipts"
  add_foreign_key "goods_receipt_items", "product_packaging_levels", column: ["packaging_level_id", "product_id"], primary_key: ["id", "product_id"], name: "fk_goods_receipt_items_packaging_level_same_product"
  add_foreign_key "goods_receipt_items", "products"
  add_foreign_key "goods_receipt_items", "purchase_request_items"
  add_foreign_key "goods_receipts", "businesses"
  add_foreign_key "goods_receipts", "purchase_requests"
  add_foreign_key "goods_receipts", "suppliers"
  add_foreign_key "goods_receipts", "users", column: "confirmed_by_id"
  add_foreign_key "goods_receipts", "users", column: "created_by_id"
  add_foreign_key "goods_receipts", "users", column: "decided_by_id"
  add_foreign_key "goods_receipts", "users", column: "voided_by_id"
  add_foreign_key "goods_receipts", "warehouses"
  add_foreign_key "holidays", "businesses"
  add_foreign_key "holidays", "users", column: "created_by_id"
  add_foreign_key "inventory_access_scope_branches", "branches"
  add_foreign_key "inventory_access_scope_branches", "inventory_access_scopes", on_delete: :cascade
  add_foreign_key "inventory_access_scopes", "businesses"
  add_foreign_key "inventory_access_scopes", "users", on_delete: :cascade
  add_foreign_key "inventory_average_cost_changes", "businesses"
  add_foreign_key "inventory_average_cost_changes", "inventory_movements"
  add_foreign_key "inventory_average_cost_changes", "products"
  add_foreign_key "inventory_average_cost_changes", "users", column: "actor_id"
  add_foreign_key "inventory_movements", "branches"
  add_foreign_key "inventory_movements", "businesses"
  add_foreign_key "inventory_movements", "products"
  add_foreign_key "inventory_movements", "warehouses"
  add_foreign_key "inventory_packaging_entries", "businesses"
  add_foreign_key "inventory_packaging_entries", "inventory_movements"
  add_foreign_key "inventory_packaging_entries", "product_packaging_levels", column: ["packaging_level_id", "product_id"], primary_key: ["id", "product_id"], name: "fk_inventory_packaging_entries_level_same_product"
  add_foreign_key "inventory_packaging_entries", "products"
  add_foreign_key "inventory_packaging_entries", "warehouses"
  add_foreign_key "inventory_unit_conversion_lines", "inventory_movements", column: "in_movement_id"
  add_foreign_key "inventory_unit_conversion_lines", "inventory_movements", column: "out_movement_id"
  add_foreign_key "inventory_unit_conversion_lines", "inventory_unit_conversions"
  add_foreign_key "inventory_unit_conversion_lines", "warehouses"
  add_foreign_key "inventory_unit_conversions", "businesses"
  add_foreign_key "inventory_unit_conversions", "products"
  add_foreign_key "inventory_unit_conversions", "users", column: "posted_by_id"
  add_foreign_key "inventory_unit_conversions", "users", column: "voided_by_id"
  add_foreign_key "job_titles", "businesses"
  add_foreign_key "laundry_batch_consumptions", "branches", column: "laundry_branch_id"
  add_foreign_key "laundry_batch_consumptions", "inventory_movements"
  add_foreign_key "laundry_batch_consumptions", "laundry_batches"
  add_foreign_key "laundry_batch_consumptions", "products"
  add_foreign_key "laundry_batches", "branches", column: "laundry_branch_id"
  add_foreign_key "laundry_batches", "businesses"
  add_foreign_key "laundry_batches", "towel_types"
  add_foreign_key "laundry_batches", "users", column: "completed_by_id"
  add_foreign_key "laundry_batches", "users", column: "created_by_id"
  add_foreign_key "laundry_batches", "users", column: "operator_id"
  add_foreign_key "laundry_batches", "users", column: "voided_by_id"
  add_foreign_key "laundry_standard_cost_rates", "businesses"
  add_foreign_key "laundry_standard_cost_rates", "towel_types"
  add_foreign_key "laundry_standard_cost_rates", "users", column: "created_by_id"
  add_foreign_key "messaging_deliveries", "businesses"
  add_foreign_key "messaging_deliveries", "messaging_deliveries", column: "fallback_of_id", name: "fk_messaging_deliveries_fallback_of", on_delete: :nullify
  add_foreign_key "messaging_delivery_events", "messaging_deliveries", column: "delivery_id", name: "fk_messaging_delivery_events_delivery", on_delete: :cascade
  add_foreign_key "notifications", "users"
  add_foreign_key "obligation_deductions", "employee_obligations"
  add_foreign_key "obligation_deductions", "payroll_periods"
  add_foreign_key "obligation_postponements", "employee_obligations"
  add_foreign_key "obligation_postponements", "users", column: "performed_by_id"
  add_foreign_key "payment_methods", "businesses"
  add_foreign_key "payroll_adjustment_edits", "businesses"
  add_foreign_key "payroll_adjustment_edits", "payroll_adjustments"
  add_foreign_key "payroll_adjustment_edits", "users", column: "edited_by_id"
  add_foreign_key "payroll_adjustments", "businesses"
  add_foreign_key "payroll_adjustments", "payroll_periods"
  add_foreign_key "payroll_adjustments", "users"
  add_foreign_key "payroll_adjustments", "users", column: "approved_by_id"
  add_foreign_key "payroll_adjustments", "users", column: "created_by_id"
  add_foreign_key "payroll_adjustments", "users", column: "rejected_by_id"
  add_foreign_key "payroll_adjustments", "users", column: "reviewed_by_id"
  add_foreign_key "payroll_audit_logs", "payroll_periods"
  add_foreign_key "payroll_audit_logs", "users", column: "actor_id"
  add_foreign_key "payroll_entries", "payroll_periods"
  add_foreign_key "payroll_entries", "users"
  add_foreign_key "payroll_line_items", "payroll_entries"
  add_foreign_key "payroll_line_items", "users", column: "reviewed_by_id"
  add_foreign_key "payroll_period_branch_reviews", "branches"
  add_foreign_key "payroll_period_branch_reviews", "payroll_periods"
  add_foreign_key "payroll_period_branch_reviews", "users", column: "reviewer_id"
  add_foreign_key "payroll_periods", "branches"
  add_foreign_key "payroll_periods", "businesses"
  add_foreign_key "payroll_periods", "users", column: "finalized_by_id"
  add_foreign_key "payroll_periods", "users", column: "generated_by_id"
  add_foreign_key "payroll_snapshots", "payroll_periods"
  add_foreign_key "payroll_snapshots", "users", column: "taken_by_id"
  add_foreign_key "penalty_rules", "shifts"
  add_foreign_key "pending_audit_event_attempts", "businesses"
  add_foreign_key "pending_audit_event_attempts", "pending_audit_events", column: ["pending_audit_event_id", "business_id"], primary_key: ["id", "business_id"], name: "fk_pending_audit_event_attempts_same_business"
  add_foreign_key "pending_audit_events", "audit_logs"
  add_foreign_key "pending_audit_events", "businesses"
  add_foreign_key "pending_audit_events", "durable_audit_receipts", column: ["entry_key", "audit_log_id"], primary_key: ["entry_key", "audit_log_id"], name: "fk_pending_audit_events_resolved_by_own_receipt"
  add_foreign_key "pending_audit_events", "users", column: "actor_id"
  add_foreign_key "performance_observations", "businesses"
  add_foreign_key "performance_observations", "evaluation_criteria"
  add_foreign_key "performance_observations", "users", column: "employee_id"
  add_foreign_key "performance_observations", "users", column: "observed_by_id"
  add_foreign_key "performance_review_scores", "evaluation_criteria"
  add_foreign_key "performance_review_scores", "performance_reviews"
  add_foreign_key "performance_reviews", "branches"
  add_foreign_key "performance_reviews", "businesses"
  add_foreign_key "performance_reviews", "departments"
  add_foreign_key "performance_reviews", "users", column: "employee_id"
  add_foreign_key "performance_reviews", "users", column: "reviewer_id"
  add_foreign_key "permission_role_branch_scopes", "branches", column: ["branch_id", "business_id"], primary_key: ["id", "business_id"], name: "fk_permission_role_branch_scopes_branch_same_business"
  add_foreign_key "permission_role_branch_scopes", "businesses"
  add_foreign_key "permission_role_branch_scopes", "permission_roles", column: ["permission_role_id", "business_id"], primary_key: ["id", "business_id"], name: "fk_permission_role_branch_scopes_role_same_business", on_delete: :cascade
  add_foreign_key "permission_role_warehouse_scopes", "businesses"
  add_foreign_key "permission_role_warehouse_scopes", "permission_roles", on_delete: :cascade
  add_foreign_key "permission_role_warehouse_scopes", "warehouses"
  add_foreign_key "permission_roles", "businesses"
  add_foreign_key "phone_session_generation_events", "businesses", name: "fk_phone_session_generation_events_business"
  add_foreign_key "pos_import_ignored_rows", "businesses"
  add_foreign_key "pos_import_ignored_rows", "pos_imports"
  add_foreign_key "pos_import_ignored_rows", "users", column: "ignored_by_id"
  add_foreign_key "pos_imports", "businesses"
  add_foreign_key "pos_imports", "users", column: "imported_by_id"
  add_foreign_key "pos_terminals", "branches"
  add_foreign_key "pos_terminals", "businesses"
  add_foreign_key "pos_transactions", "branches"
  add_foreign_key "pos_transactions", "businesses"
  add_foreign_key "pos_transactions", "pos_imports"
  add_foreign_key "product_barcodes", "businesses"
  add_foreign_key "product_barcodes", "product_variants", column: "variant_id"
  add_foreign_key "product_barcodes", "products"
  add_foreign_key "product_categories", "businesses"
  add_foreign_key "product_images", "businesses"
  add_foreign_key "product_images", "products"
  add_foreign_key "product_packaging_levels", "businesses"
  add_foreign_key "product_packaging_levels", "products"
  add_foreign_key "product_packaging_levels", "users", column: "created_by_id"
  add_foreign_key "product_packaging_levels", "users", column: "retired_by_id"
  add_foreign_key "product_variants", "products"
  add_foreign_key "product_warehouse_settings", "businesses"
  add_foreign_key "product_warehouse_settings", "products"
  add_foreign_key "product_warehouse_settings", "users", column: "created_by_id"
  add_foreign_key "product_warehouse_settings", "users", column: "status_changed_by_id"
  add_foreign_key "product_warehouse_settings", "users", column: "updated_by_id"
  add_foreign_key "product_warehouse_settings", "warehouses"
  add_foreign_key "products", "brands"
  add_foreign_key "products", "businesses"
  add_foreign_key "products", "product_categories"
  add_foreign_key "products", "products", column: "parent_product_id", on_delete: :nullify
  add_foreign_key "products", "suppliers", column: "default_supplier_id"
  add_foreign_key "purchase_request_advances", "businesses"
  add_foreign_key "purchase_request_advances", "custody_accounts"
  add_foreign_key "purchase_request_advances", "custody_accounts", column: "recipient_custody_account_id"
  add_foreign_key "purchase_request_advances", "custody_transactions", column: "funding_reversal_transaction_id"
  add_foreign_key "purchase_request_advances", "custody_transactions", column: "funding_transaction_id"
  add_foreign_key "purchase_request_advances", "financial_settlements"
  add_foreign_key "purchase_request_advances", "purchase_requests"
  add_foreign_key "purchase_request_advances", "users", column: "cancelled_by_id"
  add_foreign_key "purchase_request_advances", "users", column: "confirmed_by_id"
  add_foreign_key "purchase_request_advances", "users", column: "created_by_id"
  add_foreign_key "purchase_request_advances", "users", column: "reversed_by_id"
  add_foreign_key "purchase_request_items", "product_packaging_levels", column: ["packaging_level_id", "product_id"], primary_key: ["id", "product_id"], name: "fk_purchase_request_items_packaging_level_same_product"
  add_foreign_key "purchase_request_items", "products"
  add_foreign_key "purchase_request_items", "purchase_requests"
  add_foreign_key "purchase_request_items", "suppliers"
  add_foreign_key "purchase_request_items", "warehouses", column: "source_warehouse_id"
  add_foreign_key "purchase_requests", "businesses"
  add_foreign_key "purchase_requests", "suppliers"
  add_foreign_key "purchase_requests", "users", column: "approved_by_id"
  add_foreign_key "purchase_requests", "users", column: "cancelled_by_id"
  add_foreign_key "purchase_requests", "users", column: "closed_remaining_by_id"
  add_foreign_key "purchase_requests", "users", column: "created_by_id"
  add_foreign_key "purchase_requests", "users", column: "rejected_by_id"
  add_foreign_key "purchase_requests", "users", column: "responsible_employee_id"
  add_foreign_key "purchase_requests", "users", column: "submitted_by_id"
  add_foreign_key "purchase_requests", "warehouses"
  add_foreign_key "recurring_expense_allocations", "branches"
  add_foreign_key "recurring_expense_allocations", "recurring_expenses"
  add_foreign_key "recurring_expenses", "branches"
  add_foreign_key "recurring_expenses", "businesses"
  add_foreign_key "recurring_expenses", "expense_categories"
  add_foreign_key "recurring_expenses", "expense_types"
  add_foreign_key "recurring_expenses", "users", column: "created_by_id"
  add_foreign_key "registration_request_profiles", "registration_requests"
  add_foreign_key "registration_requests", "business_registration_links", column: "registration_link_id"
  add_foreign_key "registration_requests", "businesses"
  add_foreign_key "registration_requests", "users"
  add_foreign_key "registration_requests", "users", column: "reviewed_by_id"
  add_foreign_key "remaining_deposit_balance_transactions", "bank_disputes"
  add_foreign_key "remaining_deposit_balance_transactions", "custody_transactions"
  add_foreign_key "remaining_deposit_balance_transactions", "payment_methods"
  add_foreign_key "remaining_deposit_balance_transactions", "remaining_deposit_balances"
  add_foreign_key "remaining_deposit_balance_transactions", "users", column: "new_responsible_user_id"
  add_foreign_key "remaining_deposit_balance_transactions", "users", column: "performed_by_id"
  add_foreign_key "remaining_deposit_balance_transactions", "users", column: "previous_responsible_user_id"
  add_foreign_key "remaining_deposit_balances", "branches"
  add_foreign_key "remaining_deposit_balances", "businesses"
  add_foreign_key "remaining_deposit_balances", "daily_reconciliations"
  add_foreign_key "remaining_deposit_balances", "till_deposits"
  add_foreign_key "remaining_deposit_balances", "users", column: "created_by_id"
  add_foreign_key "remaining_deposit_balances", "users", column: "responsible_user_id"
  add_foreign_key "salary_payment_holds", "businesses"
  add_foreign_key "salary_payment_holds", "users"
  add_foreign_key "salary_payment_holds", "users", column: "created_by_id"
  add_foreign_key "salary_payment_holds", "users", column: "released_by_id"
  add_foreign_key "salary_payment_withholdings", "businesses"
  add_foreign_key "salary_payment_withholdings", "payroll_entries"
  add_foreign_key "salary_payment_withholdings", "salary_payment_holds"
  add_foreign_key "salary_payment_withholdings", "users", column: "disbursed_by_id"
  add_foreign_key "salary_payment_withholdings", "users", column: "voided_by_id"
  add_foreign_key "salary_payment_withholdings", "users", column: "withheld_by_id"
  add_foreign_key "salary_profiles", "users"
  add_foreign_key "sales_imports", "businesses"
  add_foreign_key "sales_imports", "users", column: "imported_by_id"
  add_foreign_key "sales_transactions", "branches"
  add_foreign_key "sales_transactions", "businesses"
  add_foreign_key "sales_transactions", "daily_reconciliations"
  add_foreign_key "sales_transactions", "sales_imports"
  add_foreign_key "services", "businesses"
  add_foreign_key "shift_assignments", "branches"
  add_foreign_key "shift_assignments", "shift_rule_profiles"
  add_foreign_key "shift_assignments", "shift_templates", column: "source_template_id"
  add_foreign_key "shift_assignments", "shifts"
  add_foreign_key "shift_assignments", "users"
  add_foreign_key "shift_assignments", "users", column: "created_by_id"
  add_foreign_key "shift_assignments", "users", column: "ended_by_id"
  add_foreign_key "shift_rule_profiles", "businesses"
  add_foreign_key "shift_template_entries", "branches"
  add_foreign_key "shift_template_entries", "shift_rule_profiles"
  add_foreign_key "shift_template_entries", "shift_templates"
  add_foreign_key "shift_template_entries", "shifts"
  add_foreign_key "shift_templates", "businesses"
  add_foreign_key "shift_templates", "users", column: "created_by_id"
  add_foreign_key "shifts", "businesses"
  add_foreign_key "solid_queue_blocked_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_claimed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_failed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_ready_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_recurring_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_scheduled_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "stock_adjustment_items", "products"
  add_foreign_key "stock_adjustment_items", "stock_adjustments"
  add_foreign_key "stock_adjustments", "businesses"
  add_foreign_key "stock_adjustments", "stock_counts", on_delete: :restrict
  add_foreign_key "stock_adjustments", "users", column: "created_by_id"
  add_foreign_key "stock_adjustments", "users", column: "voided_by_id"
  add_foreign_key "stock_adjustments", "warehouses"
  add_foreign_key "stock_count_items", "products"
  add_foreign_key "stock_count_items", "stock_counts"
  add_foreign_key "stock_count_submissions", "businesses"
  add_foreign_key "stock_count_submissions", "products"
  add_foreign_key "stock_count_submissions", "stock_count_items"
  add_foreign_key "stock_count_submissions", "stock_counts"
  add_foreign_key "stock_count_submissions", "users", column: "submitted_by_id"
  add_foreign_key "stock_count_submissions", "warehouses"
  add_foreign_key "stock_counts", "businesses"
  add_foreign_key "stock_counts", "stock_adjustments"
  add_foreign_key "stock_counts", "users", column: "approved_by_id"
  add_foreign_key "stock_counts", "users", column: "cancelled_by_id"
  add_foreign_key "stock_counts", "users", column: "completed_by_id"
  add_foreign_key "stock_counts", "users", column: "created_by_id"
  add_foreign_key "stock_counts", "warehouses"
  add_foreign_key "stock_issue_import_batches", "branches"
  add_foreign_key "stock_issue_import_batches", "businesses"
  add_foreign_key "stock_issue_import_batches", "stock_issues"
  add_foreign_key "stock_issue_import_batches", "users", column: "created_by_id"
  add_foreign_key "stock_issue_import_batches", "warehouses"
  add_foreign_key "stock_issue_import_rows", "products"
  add_foreign_key "stock_issue_import_rows", "stock_issue_import_batches", column: "batch_id"
  add_foreign_key "stock_issue_import_rows", "stock_issue_items"
  add_foreign_key "stock_issue_items", "product_packaging_levels", column: ["packaging_level_id", "product_id"], primary_key: ["id", "product_id"], name: "fk_stock_issue_items_packaging_level_same_product"
  add_foreign_key "stock_issue_items", "products"
  add_foreign_key "stock_issue_items", "stock_issues"
  add_foreign_key "stock_issues", "branches"
  add_foreign_key "stock_issues", "businesses"
  add_foreign_key "stock_issues", "users", column: "approved_by_id"
  add_foreign_key "stock_issues", "users", column: "cancelled_by_id"
  add_foreign_key "stock_issues", "users", column: "created_by_id"
  add_foreign_key "stock_issues", "users", column: "issued_by_id"
  add_foreign_key "stock_issues", "users", column: "rejected_by_id"
  add_foreign_key "stock_issues", "users", column: "submitted_by_id"
  add_foreign_key "stock_issues", "users", column: "voided_by_id"
  add_foreign_key "stock_issues", "warehouses"
  add_foreign_key "stock_transfer_items", "product_packaging_levels", column: ["packaging_level_id", "product_id"], primary_key: ["id", "product_id"], name: "fk_stock_transfer_items_packaging_level_same_product"
  add_foreign_key "stock_transfer_items", "products"
  add_foreign_key "stock_transfer_items", "stock_transfers"
  add_foreign_key "stock_transfer_receipt_lines", "stock_transfer_items"
  add_foreign_key "stock_transfer_receipt_lines", "stock_transfer_receipts"
  add_foreign_key "stock_transfer_receipts", "businesses"
  add_foreign_key "stock_transfer_receipts", "stock_transfers"
  add_foreign_key "stock_transfer_receipts", "users", column: "received_by_id"
  add_foreign_key "stock_transfer_resolutions", "businesses"
  add_foreign_key "stock_transfer_resolutions", "stock_transfer_items"
  add_foreign_key "stock_transfer_resolutions", "stock_transfers"
  add_foreign_key "stock_transfer_resolutions", "users", column: "resolved_by_id"
  add_foreign_key "stock_transfers", "businesses"
  add_foreign_key "stock_transfers", "users", column: "approved_by_id"
  add_foreign_key "stock_transfers", "users", column: "cancelled_by_id"
  add_foreign_key "stock_transfers", "users", column: "created_by_id"
  add_foreign_key "stock_transfers", "users", column: "dispatched_by_id"
  add_foreign_key "stock_transfers", "users", column: "rejected_by_id"
  add_foreign_key "stock_transfers", "users", column: "submitted_by_id"
  add_foreign_key "stock_transfers", "users", column: "voided_by_id"
  add_foreign_key "stock_transfers", "warehouses", column: "destination_warehouse_id"
  add_foreign_key "stock_transfers", "warehouses", column: "source_warehouse_id"
  add_foreign_key "suppliers", "businesses"
  add_foreign_key "till_deposits", "daily_reconciliations"
  add_foreign_key "till_deposits", "payment_methods"
  add_foreign_key "till_deposits", "users", column: "deposited_by_id"
  add_foreign_key "till_deposits", "users", column: "ignored_by_id"
  add_foreign_key "till_deposits", "users", column: "voided_by_id"
  add_foreign_key "till_handover_amounts", "payment_methods"
  add_foreign_key "till_handover_amounts", "till_handovers"
  add_foreign_key "till_handovers", "daily_reconciliations"
  add_foreign_key "till_handovers", "till_handovers", column: "corrects_handover_id"
  add_foreign_key "till_handovers", "till_handovers", column: "reversal_of_handover_id"
  add_foreign_key "till_handovers", "users", column: "cancelled_by_id"
  add_foreign_key "till_handovers", "users", column: "from_user_id"
  add_foreign_key "till_handovers", "users", column: "rejected_by_id"
  add_foreign_key "till_handovers", "users", column: "reversed_by_id"
  add_foreign_key "till_handovers", "users", column: "superseded_by_id"
  add_foreign_key "till_handovers", "users", column: "to_user_id"
  add_foreign_key "till_refunds", "daily_reconciliations"
  add_foreign_key "till_refunds", "payment_methods"
  add_foreign_key "till_refunds", "users", column: "processed_by_id"
  add_foreign_key "till_session_amounts", "daily_reconciliations"
  add_foreign_key "till_session_amounts", "payment_methods"
  add_foreign_key "till_sessions", "daily_reconciliations"
  add_foreign_key "till_sessions", "users", column: "closed_by_id"
  add_foreign_key "till_sessions", "users", column: "current_holder_id"
  add_foreign_key "till_sessions", "users", column: "depositor_id"
  add_foreign_key "towel_adjustments", "branches"
  add_foreign_key "towel_adjustments", "businesses"
  add_foreign_key "towel_adjustments", "towel_types"
  add_foreign_key "towel_adjustments", "users", column: "created_by_id"
  add_foreign_key "towel_ledger_entries", "branches"
  add_foreign_key "towel_ledger_entries", "businesses"
  add_foreign_key "towel_ledger_entries", "towel_types"
  add_foreign_key "towel_ledger_entries", "users", column: "created_by_id"
  add_foreign_key "towel_transfer_items", "towel_transfers"
  add_foreign_key "towel_transfer_items", "towel_types"
  add_foreign_key "towel_transfers", "branches", column: "destination_branch_id"
  add_foreign_key "towel_transfers", "branches", column: "source_branch_id"
  add_foreign_key "towel_transfers", "businesses"
  add_foreign_key "towel_transfers", "users", column: "cancelled_by_id"
  add_foreign_key "towel_transfers", "users", column: "created_by_id"
  add_foreign_key "towel_transfers", "users", column: "dispatched_by_id"
  add_foreign_key "towel_transfers", "users", column: "received_by_id"
  add_foreign_key "towel_types", "businesses"
  add_foreign_key "user_audit_logs", "users", column: "actor_id"
  add_foreign_key "user_audit_logs", "users", column: "target_user_id"
  add_foreign_key "users", "businesses"
  add_foreign_key "users", "departments"
  add_foreign_key "users", "permission_roles", on_delete: :nullify
  add_foreign_key "verification_challenges", "businesses"
  add_foreign_key "verification_challenges", "messaging_deliveries", column: "last_delivery_id", name: "fk_verification_challenges_last_delivery", on_delete: :nullify
  add_foreign_key "warehouse_assignments", "users"
  add_foreign_key "warehouse_assignments", "warehouses"
  add_foreign_key "warehouse_branch_supplies", "branches"
  add_foreign_key "warehouse_branch_supplies", "businesses"
  add_foreign_key "warehouse_branch_supplies", "users", column: "created_by_id"
  add_foreign_key "warehouse_branch_supplies", "users", column: "updated_by_id"
  add_foreign_key "warehouse_branch_supplies", "warehouses"
  add_foreign_key "warehouses", "branches"
  add_foreign_key "warehouses", "branches", column: "associated_branch_id"
  add_foreign_key "warehouses", "businesses"

  # Functions and triggers (config/initializers/schema_dumper_database_guards.rb).
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.audit_append_only_guard()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      RAISE EXCEPTION '% is append-only', TG_TABLE_NAME USING ERRCODE = 'restrict_violation';
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.businesses_phone_session_after()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    DECLARE
      cause   text := public.phone_session_business_cause(OLD.active, NEW.active, OLD.settings, NEW.settings,
                                                          OLD.phone_country, NEW.phone_country);
      reason  text;
      revoked integer;
      at      timestamp := timezone('UTC', now());
    BEGIN
      IF cause IS NULL THEN
        RAISE EXCEPTION 'phone session generation advanced without a cause' USING ERRCODE = 'internal_error';
      END IF;
      reason := CASE cause WHEN 'business_deactivated' THEN 'business_deactivated'
                           WHEN 'feature_disabled'     THEN 'feature_disabled'
                           ELSE 'contact_changed' END;
      WITH doomed AS (
        SELECT id FROM public.api_sessions
         WHERE business_id = NEW.id AND sign_in_method = 'phone_otp' AND revoked_at IS NULL
         ORDER BY id
           FOR UPDATE
      ), done AS (
        UPDATE public.api_sessions s SET revoked_at = at, revoked_reason = reason, updated_at = at
          FROM doomed WHERE s.id = doomed.id AND s.revoked_at IS NULL
        RETURNING 1
      )
      SELECT count(*) INTO revoked FROM done;
    
      INSERT INTO public.phone_session_generation_events
        (business_id, generation_before, generation_after, cause, revoked_count, created_at)
      VALUES (NEW.id, OLD.phone_session_generation, NEW.phone_session_generation, cause, revoked, at);
      RETURN NULL;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.businesses_phone_session_before()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF TG_OP = 'INSERT' THEN
        IF NEW.phone_session_generation IS DISTINCT FROM 1 THEN
          RAISE EXCEPTION 'businesses.phone_session_generation starts at 1' USING ERRCODE = 'check_violation';
        END IF;
        RETURN NEW;
      END IF;
      -- Guard first: any write of the column by the statement or an earlier trigger is refused.
      IF NEW.phone_session_generation IS DISTINCT FROM OLD.phone_session_generation THEN
        RAISE EXCEPTION 'businesses.phone_session_generation is maintained by the database' USING ERRCODE = 'check_violation';
      END IF;
      IF public.phone_session_business_cause(OLD.active, NEW.active, OLD.settings, NEW.settings,
                                             OLD.phone_country, NEW.phone_country) IS NOT NULL THEN
        NEW.phone_session_generation := OLD.phone_session_generation + 1;   -- exactly once per row update
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.employee_attendance_requirements_append_only()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      RAISE EXCEPTION 'employee_attendance_requirements is append-only' USING ERRCODE = 'restrict_violation';
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.inventory_average_cost_changes_append_only()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      RAISE EXCEPTION 'inventory_average_cost_changes is append-only (% refused)', TG_OP
        USING ERRCODE = 'check_violation', CONSTRAINT = 'inventory_average_cost_changes_append_only';
    END
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.inventory_movement_branch_frozen()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF NEW.branch_id IS DISTINCT FROM OLD.branch_id THEN
        RAISE EXCEPTION 'inventory movement %: its branch attribution never changes', OLD.id
          USING ERRCODE = 'check_violation';
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.inventory_movements_transit_legs()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    DECLARE
      transit boolean;
    BEGIN
      SELECT kind = 'transit' INTO transit FROM warehouses WHERE id = NEW.warehouse_id;
      IF coalesce(transit, false) <> (NEW.reason IN ('transit_in', 'transit_out', 'transfer_loss')) THEN
        RAISE EXCEPTION 'inventory movement % in warehouse %: the transit warehouse takes only transit legs, and transit legs only go there',
          NEW.reason, NEW.warehouse_id USING ERRCODE = 'check_violation';
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.inventory_packaging_entries_append_only()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      RAISE EXCEPTION 'inventory_packaging_entries is append-only (% refused)', TG_OP
        USING ERRCODE = 'check_violation', CONSTRAINT = 'inventory_packaging_entries_append_only';
    END
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.pending_audit_events_guard()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'pending_audit_events rows are never deleted' USING ERRCODE = 'restrict_violation';
      END IF;
      IF OLD.resolved_at IS NOT NULL THEN
        RAISE EXCEPTION 'a resolved pending audit event never changes' USING ERRCODE = 'restrict_violation';
      END IF;
      IF NEW.id IS DISTINCT FROM OLD.id OR NEW.entry_key IS DISTINCT FROM OLD.entry_key
         OR NEW.business_id IS DISTINCT FROM OLD.business_id OR NEW.actor_id IS DISTINCT FROM OLD.actor_id
         OR NEW.auditable_type IS DISTINCT FROM OLD.auditable_type OR NEW.auditable_id IS DISTINCT FROM OLD.auditable_id
         OR NEW.action IS DISTINCT FROM OLD.action OR NEW.payload IS DISTINCT FROM OLD.payload
         OR NEW.attempted_at IS DISTINCT FROM OLD.attempted_at OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'pending audit event identity and payload never change' USING ERRCODE = 'restrict_violation';
      END IF;
      IF NEW.attempts < OLD.attempts THEN
        RAISE EXCEPTION 'pending audit event attempts never decrease' USING ERRCODE = 'restrict_violation';
      END IF;
      IF OLD.escalated_at IS NOT NULL AND NEW.escalated_at IS DISTINCT FROM OLD.escalated_at THEN
        RAISE EXCEPTION 'pending audit event escalation is set once' USING ERRCODE = 'restrict_violation';
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.permission_role_warehouse_scopes_same_business()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM permission_roles WHERE id = NEW.permission_role_id AND business_id = NEW.business_id)
         OR NOT EXISTS (SELECT 1 FROM warehouses WHERE id = NEW.warehouse_id AND business_id = NEW.business_id) THEN
        RAISE EXCEPTION 'permission_role_warehouse_scopes: role, warehouse and business must be the same business'
          USING ERRCODE = 'check_violation';
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.phone_session_binding_immutable()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF NEW.feature_generation  IS DISTINCT FROM OLD.feature_generation
      OR NEW.business_generation IS DISTINCT FROM OLD.business_generation
      OR NEW.user_generation     IS DISTINCT FROM OLD.user_generation
      OR (TG_TABLE_NAME = 'api_sessions'
          AND (to_jsonb(NEW) ->> 'sign_in_method' IS DISTINCT FROM to_jsonb(OLD) ->> 'sign_in_method'
            OR to_jsonb(NEW) ->> 'transport'      IS DISTINCT FROM to_jsonb(OLD) ->> 'transport')) THEN
        RAISE EXCEPTION '% phone sign-in binding is immutable', TG_TABLE_NAME USING ERRCODE = 'check_violation';
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.phone_session_business_cause(old_active boolean, new_active boolean, old_settings text, new_settings text, old_country text, new_country text)
     RETURNS text
     LANGUAGE plpgsql
     IMMUTABLE
    AS $function$
    DECLARE
      old_override text;
      new_override text;
    BEGIN
      IF old_active AND NOT new_active THEN
        RETURN 'business_deactivated';
      END IF;
      IF new_settings IS DISTINCT FROM old_settings THEN
        old_override := public.phone_sign_in_override(old_settings);
        new_override := public.phone_sign_in_override(new_settings);
        -- Any override change to something other than JSON true can reduce availability
        -- (true→false, true→absent, absent→false); advancing on all of them is fail-closed.
        -- 'unreadable' always advances: Ruby can read documents jsonb refuses (for example a
        -- "\u0000" escape), so two unreadable versions may hide an on → off change.
        IF new_override = 'unreadable'
           OR (new_override IS DISTINCT FROM old_override AND new_override <> 'true') THEN
          RETURN 'feature_disabled';
        END IF;
      END IF;
      IF new_country IS DISTINCT FROM old_country THEN
        RETURN 'phone_country_changed';
      END IF;
      RETURN NULL;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.phone_session_event_insert_guard()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF pg_trigger_depth() < 2 THEN
        RAISE EXCEPTION '% rows are written only by the database', TG_TABLE_NAME USING ERRCODE = 'restrict_violation';
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.phone_session_user_cause(old_phone text, new_phone text, old_status text, new_status text)
     RETURNS text
     LANGUAGE plpgsql
     IMMUTABLE
    AS $function$
    DECLARE
      old_trusted boolean := COALESCE(old_status IN ('legacy','verified'), false);
      new_trusted boolean := COALESCE(new_status IN ('legacy','verified'), false);
    BEGIN
      IF new_phone IS DISTINCT FROM old_phone THEN
        IF NULLIF(btrim(new_phone), '') IS NULL AND NULLIF(btrim(old_phone), '') IS NOT NULL THEN
          RETURN 'phone_number_removed';
        END IF;
        RETURN 'phone_number_changed';
      END IF;
      IF old_trusted AND NOT new_trusted THEN RETURN 'phone_trust_lost'; END IF;
      IF new_trusted AND NOT old_trusted THEN RETURN 'phone_trust_gained'; END IF;
      RETURN NULL;   -- legacy↔verified, unverified↔NULL, no change
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.phone_sign_in_override(settings text)
     RETURNS text
     LANGUAGE plpgsql
     IMMUTABLE
    AS $function$
    DECLARE
      doc jsonb;
      flows jsonb;
      value jsonb;
    BEGIN
      IF settings IS NULL OR btrim(settings) = '' THEN
        RETURN 'absent';
      END IF;
      BEGIN
        doc := settings::jsonb;
      EXCEPTION WHEN others THEN
        RETURN 'unreadable';
      END;
      IF jsonb_typeof(doc) <> 'object' THEN RETURN 'absent'; END IF;
      flows := doc -> 'otp_flows';
      IF flows IS NULL OR jsonb_typeof(flows) <> 'object' THEN RETURN 'absent'; END IF;
      value := flows -> 'phone_sign_in';
      IF value IS NULL OR value = 'null'::jsonb THEN RETURN 'absent'; END IF;
      IF value = 'true'::jsonb THEN RETURN 'true'; END IF;
      IF value = 'false'::jsonb THEN RETURN 'false'; END IF;
      RETURN 'unreadable';   -- any other value: not "on" (fail closed)
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.phone_sign_in_switch_after()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    DECLARE
      who     text   := COALESCE(NULLIF(current_setting('workpulse.operator', true), ''), 'direct_sql');
      why     text   := COALESCE(NULLIF(current_setting('workpulse.change_reason', true), ''), 'not given');
      actor   bigint := CASE WHEN current_setting('workpulse.actor_id', true) ~ '^[0-9]{1,18}$'
                             THEN current_setting('workpulse.actor_id', true)::bigint END;
      revoked integer := 0;
      at      timestamp := timezone('UTC', now());
    BEGIN
      IF TG_OP = 'INSERT' THEN
        INSERT INTO public.phone_sign_in_switch_events
          (change, enabled_before, enabled_after, generation_before, generation_after, operator, actor_id, reason, revoked_count, created_at)
        VALUES ('initialized', NULL, NEW.enabled, NULL, NEW.generation, left(who, 100), actor, why, 0, at);
        RETURN NULL;
      END IF;
    
      IF NEW.enabled IS NOT DISTINCT FROM OLD.enabled THEN
        RETURN NULL;                          -- no transition: no event
      END IF;
    
      IF NOT NEW.enabled THEN                 -- disabled: generation already advanced by the BEFORE trigger
        WITH doomed AS (
          SELECT id FROM public.api_sessions
           WHERE sign_in_method = 'phone_otp' AND revoked_at IS NULL
           ORDER BY id
             FOR UPDATE
        ), done AS (
          UPDATE public.api_sessions s
             SET revoked_at = at, revoked_reason = 'feature_disabled', updated_at = at
            FROM doomed
           WHERE s.id = doomed.id AND s.revoked_at IS NULL
          RETURNING 1
        )
        SELECT count(*) INTO revoked FROM done;
      END IF;
    
      INSERT INTO public.phone_sign_in_switch_events
        (change, enabled_before, enabled_after, generation_before, generation_after, operator, actor_id, reason, revoked_count, created_at)
      VALUES (CASE WHEN NEW.enabled THEN 'enabled' ELSE 'disabled' END, OLD.enabled, NEW.enabled,
              OLD.generation, NEW.generation, left(who, 100), actor, why, revoked, at);
      RETURN NULL;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.phone_sign_in_switch_before()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'phone_sign_in_switch cannot be deleted' USING ERRCODE = 'restrict_violation';
      END IF;
    
      IF TG_OP = 'INSERT' THEN
        IF NEW.generation IS NOT NULL THEN
          RAISE EXCEPTION 'phone_sign_in_switch.generation is maintained by the database' USING ERRCODE = 'check_violation';
        END IF;
        IF NEW.enabled THEN
          RAISE EXCEPTION 'phone_sign_in_switch starts disabled' USING ERRCODE = 'check_violation';
        END IF;
        -- Never reuse a value an existing phone challenge, session or event could carry.
        NEW.generation := GREATEST(
          (SELECT COALESCE(max(feature_generation), 0) FROM public.api_sessions),
          (SELECT COALESCE(max(feature_generation), 0) FROM public.verification_challenges),
          (SELECT COALESCE(max(generation_after), 0)   FROM public.phone_sign_in_switch_events)) + 1;
        NEW.changed_at := timezone('UTC', now());
        RETURN NEW;
      END IF;
    
      -- UPDATE: guard first, then advance.
      IF NEW.id IS DISTINCT FROM OLD.id OR NEW.generation IS DISTINCT FROM OLD.generation THEN
        RAISE EXCEPTION 'phone_sign_in_switch.generation is maintained by the database' USING ERRCODE = 'check_violation';
      END IF;
      IF OLD.enabled AND NOT NEW.enabled THEN
        NEW.generation := OLD.generation + 1;
      END IF;
      IF NEW.enabled IS DISTINCT FROM OLD.enabled THEN
        NEW.changed_at := timezone('UTC', now());
      ELSIF NEW.changed_at IS DISTINCT FROM OLD.changed_at THEN
        RAISE EXCEPTION 'phone_sign_in_switch.changed_at is maintained by the database' USING ERRCODE = 'check_violation';
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.product_packaging_levels_immutable()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF NEW.product_id <> OLD.product_id OR NEW.business_id <> OLD.business_id OR NEW.position <> OLD.position
         OR NEW.package_unit <> OLD.package_unit OR NEW.contains_quantity <> OLD.contains_quantity
         OR NEW.base_quantity <> OLD.base_quantity THEN
        RAISE EXCEPTION 'a packaging level is never edited; retire it and add a new one'
          USING ERRCODE = 'check_violation', CONSTRAINT = 'product_packaging_levels_immutable';
      END IF;
      IF OLD.status = 'retired' AND NEW.status <> 'retired' THEN
        RAISE EXCEPTION 'a retired packaging level stays retired'
          USING ERRCODE = 'check_violation', CONSTRAINT = 'product_packaging_levels_immutable';
      END IF;
      RETURN NEW;
    END
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.reject_transit_warehouse_reference()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    DECLARE
      column_name text;
      referenced  bigint;
    BEGIN
      FOREACH column_name IN ARRAY TG_ARGV LOOP
        referenced := (to_jsonb(NEW) ->> column_name)::bigint;
        IF referenced IS NOT NULL AND EXISTS (SELECT 1 FROM warehouses WHERE id = referenced AND kind = 'transit') THEN
          RAISE EXCEPTION '%.% cannot reference the system transit warehouse', TG_TABLE_NAME, column_name
            USING ERRCODE = 'check_violation';
        END IF;
      END LOOP;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.stock_count_submissions_guard()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION 'stock_count_submissions is append-only (% refused)', TG_OP
          USING ERRCODE = 'restrict_violation';
      END IF;
      PERFORM 1
        FROM stock_count_items i
        JOIN stock_counts c ON c.id = i.stock_count_id
       WHERE i.id = NEW.stock_count_item_id
         AND i.stock_count_id = NEW.stock_count_id
         AND i.product_id = NEW.product_id
         AND c.warehouse_id = NEW.warehouse_id
         AND c.business_id = NEW.business_id;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'stock_count_submissions: row does not match its stock count item'
          USING ERRCODE = 'check_violation';
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.stock_issue_attribution_frozen()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF OLD.status = 'issued' AND (NEW.branch_id IS DISTINCT FROM OLD.branch_id
                                    OR NEW.cost_attribution IS DISTINCT FROM OLD.cost_attribution
                                    OR NEW.unallocated_reason IS DISTINCT FROM OLD.unallocated_reason) THEN
        RAISE EXCEPTION 'stock issue %: the attribution of an issued stock issue never changes', OLD.id
          USING ERRCODE = 'check_violation';
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.stock_issue_attribution_matches_source()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    DECLARE
      source_kind   text;
      source_branch bigint;
    BEGIN
      IF NEW.cost_attribution IS NULL THEN
        RETURN NEW;
      END IF;
      SELECT kind, branch_id INTO source_kind, source_branch FROM warehouses WHERE id = NEW.warehouse_id;
      IF NEW.cost_attribution = 'warehouse_owner' THEN
        IF source_kind IS DISTINCT FROM 'branch' OR NEW.branch_id IS DISTINCT FROM source_branch THEN
          RAISE EXCEPTION 'stock issue %: warehouse_owner attribution must name the source branch warehouse''s owner', NEW.id
            USING ERRCODE = 'check_violation';
        END IF;
      ELSIF source_kind = 'branch' THEN
        RAISE EXCEPTION 'stock issue %: an issue from a branch warehouse is attributed to its owner', NEW.id
          USING ERRCODE = 'check_violation';
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.stock_transfer_ledgers_append_only()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      RAISE EXCEPTION '% is append-only (% refused)', TG_TABLE_NAME, TG_OP USING ERRCODE = 'restrict_violation';
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.users_phone_session_after()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    DECLARE
      cause   text := public.phone_session_user_cause(OLD.phone_number, NEW.phone_number,
                                                      OLD.phone_number_status, NEW.phone_number_status);
      revoked integer;
      at      timestamp := timezone('UTC', now());
    BEGIN
      IF cause IS NULL THEN
        RAISE EXCEPTION 'phone session generation advanced without a cause' USING ERRCODE = 'internal_error';
      END IF;
      WITH doomed AS (
        SELECT id FROM public.api_sessions
         WHERE user_id = NEW.id AND sign_in_method = 'phone_otp' AND revoked_at IS NULL
         ORDER BY id
           FOR UPDATE
      ), done AS (
        UPDATE public.api_sessions s SET revoked_at = at, revoked_reason = 'contact_changed', updated_at = at
          FROM doomed WHERE s.id = doomed.id AND s.revoked_at IS NULL
        RETURNING 1
      )
      SELECT count(*) INTO revoked FROM done;
    
      INSERT INTO public.user_phone_session_generation_events
        (user_id, generation_before, generation_after, cause, revoked_count, created_at)
      VALUES (NEW.id, OLD.phone_session_generation, NEW.phone_session_generation, cause, revoked, at);
      RETURN NULL;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.users_phone_session_before()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF TG_OP = 'INSERT' THEN
        IF NEW.phone_session_generation IS DISTINCT FROM 1 THEN
          RAISE EXCEPTION 'users.phone_session_generation starts at 1' USING ERRCODE = 'check_violation';
        END IF;
        RETURN NEW;
      END IF;
      IF NEW.phone_session_generation IS DISTINCT FROM OLD.phone_session_generation THEN
        RAISE EXCEPTION 'users.phone_session_generation is maintained by the database' USING ERRCODE = 'check_violation';
      END IF;
      IF public.phone_session_user_cause(OLD.phone_number, NEW.phone_number,
                                         OLD.phone_number_status, NEW.phone_number_status) IS NOT NULL THEN
        NEW.phone_session_generation := OLD.phone_session_generation + 1;   -- exactly once per row update
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE OR REPLACE FUNCTION public.warehouses_association_same_business()
     RETURNS trigger
     LANGUAGE plpgsql
    AS $function$
    BEGIN
      IF NEW.associated_branch_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.branches b WHERE b.id = NEW.associated_branch_id AND b.business_id = NEW.business_id
      ) THEN
        RAISE EXCEPTION 'warehouse % cannot be associated with a location of another business', NEW.id
          USING ERRCODE = 'check_violation';
      END IF;
      RETURN NEW;
    END;
    $function$
  SQL
  execute <<~'SQL'
    CREATE TRIGGER zz_api_sessions_phone_binding_immutable BEFORE UPDATE ON public.api_sessions FOR EACH ROW EXECUTE FUNCTION phone_session_binding_immutable();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER zz_businesses_phone_session_after AFTER UPDATE ON public.businesses FOR EACH ROW WHEN ((new.phone_session_generation <> old.phone_session_generation)) EXECUTE FUNCTION businesses_phone_session_after();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER zz_businesses_phone_session_before BEFORE INSERT OR UPDATE ON public.businesses FOR EACH ROW EXECUTE FUNCTION businesses_phone_session_before();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER durable_audit_receipts_append_only BEFORE DELETE OR UPDATE ON public.durable_audit_receipts FOR EACH ROW EXECUTE FUNCTION audit_append_only_guard();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER employee_attendance_requirements_append_only BEFORE DELETE OR UPDATE ON public.employee_attendance_requirements FOR EACH ROW EXECUTE FUNCTION employee_attendance_requirements_append_only();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER goods_receipts_operational_warehouse_only BEFORE INSERT OR UPDATE OF warehouse_id ON public.goods_receipts FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER inventory_average_cost_changes_append_only BEFORE DELETE OR UPDATE ON public.inventory_average_cost_changes FOR EACH ROW EXECUTE FUNCTION inventory_average_cost_changes_append_only();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER inventory_movements_branch_frozen BEFORE UPDATE OF branch_id ON public.inventory_movements FOR EACH ROW EXECUTE FUNCTION inventory_movement_branch_frozen();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER inventory_movements_transit_legs BEFORE INSERT OR UPDATE OF warehouse_id, reason ON public.inventory_movements FOR EACH ROW EXECUTE FUNCTION inventory_movements_transit_legs();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER inventory_packaging_entries_append_only BEFORE DELETE OR UPDATE ON public.inventory_packaging_entries FOR EACH ROW EXECUTE FUNCTION inventory_packaging_entries_append_only();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER inventory_packaging_entries_operational_warehouse_only BEFORE INSERT OR UPDATE OF warehouse_id ON public.inventory_packaging_entries FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER inventory_unit_conversion_lines_operational_warehouse_only BEFORE INSERT OR UPDATE OF warehouse_id ON public.inventory_unit_conversion_lines FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER pending_audit_event_attempts_append_only BEFORE DELETE OR UPDATE ON public.pending_audit_event_attempts FOR EACH ROW EXECUTE FUNCTION audit_append_only_guard();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER pending_audit_events_guard BEFORE DELETE OR UPDATE ON public.pending_audit_events FOR EACH ROW EXECUTE FUNCTION pending_audit_events_guard();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER permission_role_warehouse_scopes_operational_warehouse_only BEFORE INSERT OR UPDATE OF warehouse_id ON public.permission_role_warehouse_scopes FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER permission_role_warehouse_scopes_same_business BEFORE INSERT OR UPDATE ON public.permission_role_warehouse_scopes FOR EACH ROW EXECUTE FUNCTION permission_role_warehouse_scopes_same_business();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER phone_session_generation_events_append_only BEFORE DELETE OR UPDATE ON public.phone_session_generation_events FOR EACH ROW EXECUTE FUNCTION audit_append_only_guard();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER phone_session_generation_events_insert_guard BEFORE INSERT ON public.phone_session_generation_events FOR EACH ROW EXECUTE FUNCTION phone_session_event_insert_guard();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER zz_phone_sign_in_switch_after AFTER INSERT OR UPDATE ON public.phone_sign_in_switch FOR EACH ROW EXECUTE FUNCTION phone_sign_in_switch_after();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER zz_phone_sign_in_switch_before BEFORE INSERT OR DELETE OR UPDATE ON public.phone_sign_in_switch FOR EACH ROW EXECUTE FUNCTION phone_sign_in_switch_before();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER phone_sign_in_switch_events_append_only BEFORE DELETE OR UPDATE ON public.phone_sign_in_switch_events FOR EACH ROW EXECUTE FUNCTION audit_append_only_guard();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER phone_sign_in_switch_events_insert_guard BEFORE INSERT ON public.phone_sign_in_switch_events FOR EACH ROW EXECUTE FUNCTION phone_session_event_insert_guard();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER product_packaging_levels_immutable BEFORE UPDATE ON public.product_packaging_levels FOR EACH ROW EXECUTE FUNCTION product_packaging_levels_immutable();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER product_warehouse_settings_operational_warehouse_only BEFORE INSERT OR UPDATE OF warehouse_id ON public.product_warehouse_settings FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER purchase_request_items_operational_warehouse_only BEFORE INSERT OR UPDATE OF source_warehouse_id ON public.purchase_request_items FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('source_warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER purchase_requests_operational_warehouse_only BEFORE INSERT OR UPDATE OF warehouse_id ON public.purchase_requests FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER stock_adjustments_operational_warehouse_only BEFORE INSERT OR UPDATE OF warehouse_id ON public.stock_adjustments FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER stock_count_submissions_guard BEFORE INSERT OR DELETE OR UPDATE ON public.stock_count_submissions FOR EACH ROW EXECUTE FUNCTION stock_count_submissions_guard();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER stock_counts_operational_warehouse_only BEFORE INSERT OR UPDATE OF warehouse_id ON public.stock_counts FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER stock_issue_import_batches_operational_warehouse_only BEFORE INSERT OR UPDATE OF warehouse_id ON public.stock_issue_import_batches FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER stock_issues_attribution_frozen BEFORE UPDATE OF branch_id, cost_attribution, unallocated_reason ON public.stock_issues FOR EACH ROW EXECUTE FUNCTION stock_issue_attribution_frozen();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER stock_issues_attribution_matches_source BEFORE INSERT OR UPDATE OF warehouse_id, branch_id, cost_attribution ON public.stock_issues FOR EACH ROW EXECUTE FUNCTION stock_issue_attribution_matches_source();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER stock_issues_operational_warehouse_only BEFORE INSERT OR UPDATE OF warehouse_id ON public.stock_issues FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER stock_transfer_receipt_lines_append_only BEFORE DELETE OR UPDATE ON public.stock_transfer_receipt_lines FOR EACH ROW EXECUTE FUNCTION stock_transfer_ledgers_append_only();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER stock_transfer_receipts_append_only BEFORE DELETE OR UPDATE ON public.stock_transfer_receipts FOR EACH ROW EXECUTE FUNCTION stock_transfer_ledgers_append_only();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER stock_transfer_resolutions_append_only BEFORE DELETE OR UPDATE ON public.stock_transfer_resolutions FOR EACH ROW EXECUTE FUNCTION stock_transfer_ledgers_append_only();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER stock_transfers_operational_warehouse_only BEFORE INSERT OR UPDATE OF source_warehouse_id, destination_warehouse_id ON public.stock_transfers FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('source_warehouse_id', 'destination_warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER user_phone_session_generation_events_append_only BEFORE DELETE OR UPDATE ON public.user_phone_session_generation_events FOR EACH ROW EXECUTE FUNCTION audit_append_only_guard();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER user_phone_session_generation_events_insert_guard BEFORE INSERT ON public.user_phone_session_generation_events FOR EACH ROW EXECUTE FUNCTION phone_session_event_insert_guard();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER zz_users_phone_session_after AFTER UPDATE ON public.users FOR EACH ROW WHEN ((new.phone_session_generation <> old.phone_session_generation)) EXECUTE FUNCTION users_phone_session_after();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER zz_users_phone_session_before BEFORE INSERT OR UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION users_phone_session_before();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER zz_verification_challenges_phone_binding_immutable BEFORE UPDATE ON public.verification_challenges FOR EACH ROW EXECUTE FUNCTION phone_session_binding_immutable();
  SQL
  execute <<~'SQL'
    CREATE TRIGGER warehouse_assignments_operational_warehouse_only BEFORE INSERT OR UPDATE OF warehouse_id ON public.warehouse_assignments FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER warehouse_branch_supplies_operational_warehouse_only BEFORE INSERT OR UPDATE OF warehouse_id ON public.warehouse_branch_supplies FOR EACH ROW EXECUTE FUNCTION reject_transit_warehouse_reference('warehouse_id');
  SQL
  execute <<~'SQL'
    CREATE TRIGGER warehouses_association_same_business BEFORE INSERT OR UPDATE OF associated_branch_id, business_id ON public.warehouses FOR EACH ROW EXECUTE FUNCTION warehouses_association_same_business();
  SQL
end
