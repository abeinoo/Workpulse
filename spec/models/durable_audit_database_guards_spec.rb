require "rails_helper"

# R3.1 database-level protection of the durable audit record (T-R31-14). Every
# example bypasses the models — update_all / update_columns / delete_all, or
# raw inserts — so only PostgreSQL's triggers and constraints are tested. Each
# refused statement runs in its own savepoint, so the test transaction stays
# usable.
RSpec.describe "Durable audit database guards" do
  let(:now)   { Time.zone.local(2026, 11, 8, 12, 0, 0) }
  let(:event) { create(:pending_audit_event) }

  def refused(pattern = /restrict|append-only|never|violates/)
    expect { ActiveRecord::Base.transaction(requires_new: true) { yield } }
      .to raise_error(ActiveRecord::StatementInvalid, pattern)
  end

  def deliver(event)
    log = AuditLog.create!(actor_id: event.actor_id, business_id: event.business_id, auditable_type: event.auditable_type,
                           auditable_id: event.auditable_id, action: event.action)
    event.mark_delivered!(log, at: now)
    log
  end

  def events = PendingAuditEvent.where(id: event.id)

  describe "pending_audit_events" do
    it "never changes identity or payload, even through update_all" do
      other    = create(:user, business: create(:business))
      original = event.reload.attributes

      refused(/identity and payload never change/) { events.update_all(payload: {}) }
      refused(/identity and payload never change/) { events.update_all(actor_id: other.id) }
      refused(/identity and payload never change/) { events.update_all(business_id: other.business_id) }
      refused(/identity and payload never change/) { events.update_all(action: "other") }
      refused(/identity and payload never change/) { events.update_all(attempted_at: now) }
      refused(/identity and payload never change/) { events.update_all(entry_key: SecureRandom.uuid) }
      expect(event.reload.attributes).to eq(original)
    end

    it "is never deleted, even through delete_all" do
      event
      refused(/never deleted/) { events.delete_all }
      refused(/never deleted/) { ActiveRecord::Base.connection.execute("DELETE FROM pending_audit_events") }
      expect(PendingAuditEvent.exists?(event.id)).to be(true)
    end

    it "never changes once resolved, not even its schedule" do
      deliver(event)

      refused(/resolved pending audit event never changes/) { event.update_columns(escalated_at: now) }
      refused(/resolved pending audit event never changes/) { events.update_all(next_attempt_at: now) }
      refused(/never deleted/) { events.delete_all }
      expect(event.reload).to be_resolved
    end

    it "sets escalation once and never lowers the attempt count" do
      event.update_columns(attempts: 3, consecutive_failures: 3, escalated_at: now)

      refused(/escalation is set once/) { events.update_all(escalated_at: nil) }
      refused(/escalation is set once/) { events.update_all(escalated_at: now + 1.hour) }
      refused(/attempts never decrease/) { events.update_all(attempts: 2, consecutive_failures: 0) }
    end

    it "resolves only to the AuditLog receipted under its own entry key" do
      event
      foreign_log = AuditLog.create!(actor_id: event.actor_id, business_id: event.business_id,
                                     auditable_type: "User", auditable_id: event.auditable_id, action: "other_entry")
      DurableAuditReceipt.create!(entry_key: SecureRandom.uuid, audit_log: foreign_log)

      refused(/fk_pending_audit_events_resolved_by_own_receipt/) do
        events.update_all(resolved_at: now, audit_log_id: foreign_log.id, next_attempt_at: nil)
      end
    end

    it "still allows every legitimate update: failures, escalation, dispatch claims and resolution" do
      3.times { |n| event.record_failure!(error_class: "E", error_details: {}, at: now + n.minutes) }
      events.update_all(dispatch_claimed_until: now + 1.hour)
      deliver(event)

      expect(event.reload).to have_attributes(attempts: 4, escalated_at: now + 2.minutes, status: :resolved)
    end
  end

  describe "pending_audit_event_attempts" do
    def attempt_for(event, business_id: event.business_id)
      PendingAuditEventAttempt.new(pending_audit_event_id: event.id, business_id: business_id, kind: "automatic",
                                   started_at: now, finished_at: now, result: "failed")
    end

    it "is append-only, even through update_all and delete_all" do
      attempt_for(event).save!

      refused(/append-only/) { PendingAuditEventAttempt.update_all(result: "delivered") }
      refused(/append-only/) { PendingAuditEventAttempt.delete_all }
      expect(PendingAuditEventAttempt.sole.result).to eq("failed")
    end

    it "belongs to its event's business" do
      foreign_business = create(:business)

      refused(/fk_pending_audit_event_attempts_same_business|violates foreign key/) do
        attempt_for(event, business_id: foreign_business.id).save!(validate: false)
      end
    end
  end

  describe "durable_audit_receipts" do
    it "is append-only and keeps one receipt per entry key and per AuditLog" do
      log = deliver(event)
      receipt = DurableAuditReceipt.sole

      refused(/append-only/) { DurableAuditReceipt.update_all(entry_key: SecureRandom.uuid) }
      refused(/append-only/) { DurableAuditReceipt.delete_all }
      expect { ActiveRecord::Base.transaction(requires_new: true) { DurableAuditReceipt.create!(entry_key: receipt.entry_key, audit_log: create_log_like(log)) } }
        .to raise_error(ActiveRecord::RecordNotUnique)
      expect { ActiveRecord::Base.transaction(requires_new: true) { DurableAuditReceipt.create!(entry_key: SecureRandom.uuid, audit_log: log) } }
        .to raise_error(ActiveRecord::RecordNotUnique)
    end

    def create_log_like(log)
      AuditLog.create!(log.attributes.slice("actor_id", "business_id", "auditable_type", "auditable_id", "action"))
    end

    it "is protected in the model too" do
      deliver(event)
      receipt = DurableAuditReceipt.sole

      expect { receipt.update!(entry_key: SecureRandom.uuid) }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { receipt.destroy }.to raise_error(DurableAuditReceipt::DeletionNotAllowedError)
    end
  end

  it "keeps the guard functions and triggers in db/schema.rb, so a schema load recreates them" do
    schema = Rails.root.join("db/schema.rb").read

    %w[durable_audit_receipts_append_only pending_audit_event_attempts_append_only pending_audit_events_guard
       FUNCTION\ public.audit_append_only_guard FUNCTION\ public.pending_audit_events_guard].each do |name|
      expect(schema).to include(name)
    end
    expect(ActiveRecord::Base.connection.select_values("SELECT tgname FROM pg_trigger WHERE NOT tgisinternal"))
      .to contain_exactly("durable_audit_receipts_append_only", "pending_audit_event_attempts_append_only",
                          "pending_audit_events_guard",
                          "employee_attendance_requirements_append_only", # R3.2 G1 (OD-15 T2)
                          # History protection of the packaging rows and the average-cost ledger
                          # (db/migrate/20261123091000, 20261123092000); the packaging structure
                          # checks were dropped by 20261123110000 (measurement is informational).
                          "inventory_packaging_entries_append_only", "inventory_average_cost_changes_append_only",
                          "product_packaging_levels_immutable",
                          # Stock Transfer redesign, Phase A (migration 20261125100000): the system
                          # transit warehouse guards and the receipt / resolution ledgers.
                          *%w[goods_receipts purchase_requests purchase_request_items stock_adjustments stock_counts
                              stock_issues stock_issue_import_batches stock_transfers warehouse_assignments
                              warehouse_branch_supplies product_warehouse_settings inventory_packaging_entries
                              inventory_unit_conversion_lines].map { "#{_1}_operational_warehouse_only" },
                          "inventory_movements_transit_legs",
                          "stock_transfer_receipts_append_only", "stock_transfer_receipt_lines_append_only",
                          "stock_transfer_resolutions_append_only",
                          # Role warehouse scopes (20261126120000): never transit, one business.
                          "permission_role_warehouse_scopes_operational_warehouse_only",
                          "permission_role_warehouse_scopes_same_business",
                          # Stock count submissions (20261130140000): append-only count history.
                          "stock_count_submissions_guard",
                          # Stock issue cost attribution (20261202110000): source ↔ beneficiary rule
                          # and frozen attribution of issued issues and of movements.
                          "stock_issues_attribution_matches_source", "stock_issues_attribution_frozen",
                          "inventory_movements_branch_frozen",
                          # Location ↔ warehouse association (20261203100000): same business only.
                          "warehouses_association_same_business",
                          # Phone sign-in (20261221100000, M-P1): generations, session bindings, append-only events.
                          *%w[phone_sign_in_switch businesses_phone_session users_phone_session]
                            .flat_map { [ "zz_#{_1}_before", "zz_#{_1}_after" ] },
                          "zz_api_sessions_phone_binding_immutable", "zz_verification_challenges_phone_binding_immutable",
                          *%w[phone_sign_in_switch_events phone_session_generation_events user_phone_session_generation_events]
                            .flat_map { [ "#{_1}_append_only", "#{_1}_insert_guard" ] })
  end
end
