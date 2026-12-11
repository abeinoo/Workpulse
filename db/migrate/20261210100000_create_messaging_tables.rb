# Messaging infrastructure (OTP P1, docs/architecture/otp_verification_architecture.md §5.2–5.3).
#
# messaging_deliveries — append-only log of every delivery attempt on any channel.
#   No message body and no plain destination are ever stored: the destination
#   is an HMAC digest (Messaging.destination_digest). Counts feed the per-channel
#   daily budget (circuit breaker) and the callers' per-destination caps.
# messaging_channel_states — one row per channel: the circuit breaker (TQ-9).
#
# Additive only. Retention: 12 months (D15, Messaging::RetentionJob).
class CreateMessagingTables < ActiveRecord::Migration[8.1]
  def change
    create_table :messaging_deliveries do |t|
      t.string   :channel,            null: false
      t.string   :category,           null: false
      t.string   :template,           null: false
      t.string   :destination_digest, null: false
      t.string   :provider,           null: false
      t.string   :status,             null: false
      t.string   :error_code
      t.bigint   :business_id
      t.datetime :created_at,         null: false
    end
    add_foreign_key :messaging_deliveries, :businesses
    add_index :messaging_deliveries, [ :destination_digest, :category, :created_at ],
              name: "index_messaging_deliveries_on_destination_category_created"
    add_index :messaging_deliveries, [ :channel, :created_at ]
    add_index :messaging_deliveries, :created_at
    add_index :messaging_deliveries, :business_id
    add_check_constraint :messaging_deliveries, "channel IN ('sms', 'whatsapp', 'email')",
                         name: "messaging_deliveries_channel_check"
    add_check_constraint :messaging_deliveries, "status IN ('sent', 'failed', 'skipped')",
                         name: "messaging_deliveries_status_check"

    create_table :messaging_channel_states do |t|
      t.string   :channel,              null: false
      t.string   :state,                null: false, default: "closed"
      t.string   :reason
      t.datetime :opened_at
      t.datetime :reopen_at
      t.integer  :consecutive_failures, null: false, default: 0
      t.date     :budget_waived_on
      t.timestamps
    end
    add_index :messaging_channel_states, :channel, unique: true
    add_check_constraint :messaging_channel_states, "channel IN ('sms', 'whatsapp', 'email')",
                         name: "messaging_channel_states_channel_check"
    add_check_constraint :messaging_channel_states, "state IN ('closed', 'open')",
                         name: "messaging_channel_states_state_check"
    add_check_constraint :messaging_channel_states,
                         "reason IS NULL OR reason IN ('daily_budget', 'provider_failures', 'manual')",
                         name: "messaging_channel_states_reason_check"
  end
end
