require "rails_helper"

# Direct quantity entry (2026-11-30): one product's count per submission, the
# server's count time, the ledger baseline at that point, the employee, an
# append-only history, explicit recounts, idempotent retries, and inventory
# movements that carry on normally while the count is open.
RSpec.describe Inventory::StockCountSubmitter do
  let(:business)  { create(:business) }
  let!(:warehouse) { business.warehouses.create!(name: "Main") }
  let(:counter)   { user_with_stock_permissions(business, :view_stock_count_reports, :manage_stock_counts, name: "Counter") }
  let(:colleague) { user_with_stock_permissions(business, :view_stock_count_reports, :manage_stock_counts, name: "Colleague") }
  let(:approver)  { user_with_stock_permissions(business, :view_stock_count_reports, :post_stock_counts, name: "Approver") }
  let!(:shampoo)  { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10) }
  let!(:wax)      { business.products.create!(name: "Wax", sku: "WX-1", initial_cost_price: 4, average_cost_price: 4) }
  let(:owner)     { create(:user, :owner, business: business) }
  let(:branch)    { business.branches.create!(name: "Branch", active: true) }

  def receive!(product, qty)
    r = business.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
    r.items.build(product: product, quantity: qty, unit_cost: product.average_cost_price)
    expect(Inventory::GoodsReceiptPoster.new(r).call.ok?).to be(true)
    r
  end

  def issue!(product, qty)
    issue = business.stock_issues.build(warehouse: warehouse, branch: branch, issued_on: Date.current)
    issue.items.build(product: product, quantity: qty)
    expect(approve_and_post_stock_issue(issue).ok?).to be(true)
    issue.reload
  end

  def adjust!(product, diff)
    adjustment = business.stock_adjustments.build(warehouse: warehouse, adjusted_on: Date.current, reason: "damaged", created_by: owner)
    adjustment.items.build(product: product, quantity_difference: diff)
    result = Inventory::AdjustmentPoster.new(adjustment, actor: owner).call
    raise "adjustment failed: #{adjustment.errors.full_messages.to_sentence}" unless result.ok?

    adjustment
  end

  def new_count = record_stock_count!(business: business, warehouse: warehouse, counter: counter, lines: [])
  def item_of(count, product) = count.items.reload.find_by!(product: product)

  before do
    receive!(shampoo, 20)
    receive!(wax, 5)
  end

  describe "a count submission" do
    it "records the quantity, the server time, the employee, the ledger baseline and the difference — no start step" do
      count = new_count
      expect(count).to be_draft
      frozen = Time.zone.parse("2026-11-30 10:15:00")

      outcome = travel_to(frozen) { submit_count(count, counter, shampoo, 18) }

      expect(outcome).to be_ok
      expect(outcome.replayed).to be(false)
      submission = outcome.submission
      expect(submission).to have_attributes(
        stock_count_id: count.id, stock_count_item_id: item_of(count, shampoo).id, product_id: shampoo.id,
        warehouse_id: warehouse.id, business_id: business.id, submitted_by_id: counter.id, revision: 1,
        kind: "count", source: "screen", counted_quantity: 18, system_quantity: 20, difference: -2,
        submitted_at: frozen
      )
      expect(item_of(count, shampoo)).to have_attributes(counted_quantity: 18, system_quantity: 20, difference: -2,
                                                          quantity_source: "physical", counted_at: frozen, baseline_at: frozen)
      expect(count.reload).to have_attributes(status: "in_progress", started_at: frozen)
    end

    it "takes the baseline from the ledger, never from the client, and records the ledger position it covers" do
      count = new_count
      issue!(shampoo, 4)                                         # before the submission: included → 16
      outcome = submit_count(count, counter, shampoo, 15)
      last_movement = InventoryMovement.where(product: shampoo, warehouse: warehouse).maximum(:id)

      expect(outcome.submission).to have_attributes(system_quantity: 16, difference: -1, ledger_position: last_movement)
      expect(outcome.submission.reconstructed_system_quantity).to eq(16)
    end

    it "uses no ledger position for a product that never moved in the warehouse" do
      fresh = business.products.create!(name: "Gel", sku: "GL-1", initial_cost_price: 3, average_cost_price: 3)
      count = new_count
      outcome = submit_count(count, counter, fresh, 2)
      expect(outcome.submission).to have_attributes(system_quantity: 0, difference: 2, ledger_position: nil)
      expect(outcome.submission.reconstructed_system_quantity).to eq(0)
    end

    it "adds a scanned product the session did not preload" do
      count = new_count
      gel = business.products.create!(name: "Gel", sku: "GL-1", initial_cost_price: 3, average_cost_price: 3)
      outcome = Inventory::StockCountSubmitter.new(stock_count_id: count.id, actor: counter, product_id: gel.id,
                                                   counted_quantity: "3").call
      expect(outcome).to be_ok
      expect(item_of(count, gel)).to have_attributes(counted_quantity: 3, quantity_source: "physical")
    end

    it "refuses to add an inactive product by id" do
      count = new_count
      retired = business.products.create!(name: "Old", sku: "OLD-1", initial_cost_price: 1, average_cost_price: 1, active: false)
      outcome = Inventory::StockCountSubmitter.new(stock_count_id: count.id, actor: counter, product_id: retired.id,
                                                   counted_quantity: "1").call
      expect(outcome.code).to eq(:not_found)
      expect(count.items.where(product: retired)).to be_empty
    end

    it "audits the submission with its baseline, time and revision" do
      count = new_count
      outcome = submit_count(count, counter, shampoo, 18)
      entry = AuditLog.for_auditable(count).find_by!(action: "count_item")
      expect(entry.actor).to eq(counter)
      expect(entry.metadata).to include("product_id" => shampoo.id, "revision" => 1, "system_quantity" => "20",
                                        "difference" => "-2", "submission_id" => outcome.submission.id, "source" => "screen")
      expect(AuditLog.for_auditable(count).where(action: "start_counting").count).to eq(1)
    end

    it "refuses a blank, an unreadable, a negative and a fractional quantity, writing nothing" do
      count = new_count
      [ "", "abc", "-1", "2.5" ].each do |value|
        outcome = submit_count(count, counter, shampoo, value)
        expect(outcome).not_to be_ok
        expect(outcome.code).to eq(:invalid)
      end
      expect(StockCountSubmission.count).to eq(0)
      expect(item_of(count, shampoo).counted_quantity).to be_nil
      expect(count.reload).to be_draft
    end

    it "refuses an item of another count" do
      count = new_count
      other = new_count
      outcome = Inventory::StockCountSubmitter.new(stock_count_id: count.id, actor: counter,
                                                   item_id: other.items.first.id, counted_quantity: "1").call
      expect(outcome.code).to eq(:not_found)
      expect(StockCountSubmission.count).to eq(0)
    end

    it "refuses a count of another business" do
      count = new_count
      outsider = create(:user, :owner, business: create(:business))
      outcome = submit_count(count, outsider, shampoo, 1)
      expect(outcome.code).to eq(:not_found)
    end

    it "refuses a count that is no longer being counted" do
      count = record_stock_count!(business: business, warehouse: warehouse, counter: counter, lines: [ [ wax, 5 ] ], complete: true)
      outcome = submit_count(count, counter, shampoo, 18)
      expect(outcome.code).to eq(:not_editable)
      expect(item_of(count, shampoo).counted_quantity).to be_nil
    end

    it "refuses a counter without the warehouse in their counting scope (service-level reach)" do
      count = new_count
      other_warehouse = business.warehouses.create!(name: "Other")
      outsider = user_with_stock_permissions(business, :view_stock_count_reports, :manage_stock_counts,
                                             name: "Elsewhere", warehouses: [ other_warehouse ])
      outcome = submit_count(count, outsider, shampoo, 18)
      expect(outcome.code).to eq(:unreachable)
      expect(StockCountSubmission.count).to eq(0)
    end
  end

  describe "duplicates and ordering" do
    let(:count) { new_count }
    before { submit_count(count, counter, shampoo, 18, client_request_id: "req-1") }

    it "replays a repeated request (same client_request_id) without writing anything" do
      expect { @outcome = submit_count(count, counter, shampoo, 18, client_request_id: "req-1") }
        .not_to change(StockCountSubmission, :count)
      expect(@outcome).to be_ok
      expect(@outcome.replayed).to be(true)
      expect(AuditLog.for_auditable(count).where(action: "count_item").count).to eq(1)
    end

    it "acknowledges the same quantity again (a new request) without a new submission" do
      expect { @outcome = submit_count(count, colleague, shampoo, 18, client_request_id: "req-2", expected_revision: 0) }
        .not_to change(StockCountSubmission, :count)
      expect(@outcome).to be_ok
      expect(@outcome.replayed).to be(true)
    end

    it "refuses a stale request (an older revision) so it never overwrites a newer count" do
      update_count!(count, counter, shampoo, 17)                       # revision 2
      outcome = submit_count(count, colleague, shampoo, 16, expected_revision: 1)
      expect(outcome.code).to eq(:stale)
      expect(outcome.error).to include("17")
      expect(outcome.item).to have_attributes(counted_quantity: 17)
      expect(item_of(count, shampoo).counted_quantity).to eq(17)
      expect(StockCountSubmission.where(stock_count: count).count).to eq(2)
    end

    it "does not change the recorded discrepancy when stock moves after the submission" do
      issue!(shampoo, 3)
      receive!(shampoo, 7)
      adjust!(shampoo, -1)
      expect(item_of(count, shampoo)).to have_attributes(counted_quantity: 18, system_quantity: 20, difference: -2)
      submission = StockCountSubmission.find_by!(stock_count: count)
      expect(submission.reconstructed_system_quantity).to eq(20)       # still the baseline at submission
      expect(shampoo.stock_in(warehouse)).to eq(23)
    end
  end

  describe "changing a counted quantity (the same field, no Recount action)" do
    let(:count) { new_count }
    before { submit_count(count, counter, shampoo, 30, client_request_id: "first") }

    it "saves 30 then 28 as two submissions; 28 is the current count, 30 is kept internally" do
      outcome = submit_count(count, counter, shampoo, 28, client_request_id: "second", expected_revision: 1)

      expect(outcome).to be_ok
      expect(outcome.submission).to have_attributes(revision: 2, kind: "recount", counted_quantity: 28,
                                                    previous_quantity: 30, previous_source: "physical")
      expect(item_of(count, shampoo)).to have_attributes(counted_quantity: 28, system_quantity: 20, difference: 8)
      expect(item_of(count, shampoo).submissions.map { [ _1.revision, _1.counted_quantity ] }).to eq([ [ 1, 30 ], [ 2, 28 ] ])
    end

    it "needs no reason and no separate action" do
      expect(submit_count(count, counter, shampoo, 28)).to be_ok
      expect(StockCountSubmission.column_names).not_to include("reason")
      expect(Inventory::StockCountSubmitter.instance_method(:initialize).parameters.map(&:last)).not_to include(:recount, :reason)
    end

    it "records the new submission with its own time, employee and baseline" do
      issue!(shampoo, 3)                                               # 20 → 17 before the change
      outcome = travel_to(1.hour.from_now) { submit_count(count, colleague, shampoo, 16, expected_revision: 1) }

      history = item_of(count, shampoo).submissions.to_a
      expect(history.map { |s| [ s.revision, s.kind, s.counted_quantity, s.system_quantity, s.difference, s.submitted_by_id ] })
        .to eq([ [ 1, "count", 30, 20, 10, counter.id ], [ 2, "recount", 16, 17, -1, colleague.id ] ])
      expect(history.last.submitted_at).to be > history.first.submitted_at
      expect(outcome.item).to have_attributes(counted_quantity: 16, system_quantity: 17, difference: -1)
      expect(AuditLog.for_auditable(count).find_by!(action: "recount_item").metadata)
        .to include("revision" => 2, "system_quantity" => "17", "difference" => "-1")
      expect(AuditLog.for_auditable(count).find_by!(action: "recount_item").changes_json)
        .to include("counted_quantity" => [ "30", "16" ])
    end

    it "writes no history entry for an unchanged value" do
      expect { 3.times { |i| submit_count(count, counter, shampoo, 30, client_request_id: "again-#{i}", expected_revision: 1) } }
        .not_to change(StockCountSubmission, :count)
      expect(AuditLog.for_auditable(count).where(action: %w[count_item recount_item]).count).to eq(1)
    end

    it "on a row that was never physically counted is a first count" do
      expect(submit_count(count, counter, wax, 4).submission).to have_attributes(kind: "count", revision: 1)
    end
  end

  describe "history is append-only" do
    let(:count) { new_count }
    let!(:submission) { submit_count(count, counter, shampoo, 18).submission }

    it "is read-only in the model" do
      expect { submission.update!(counted_quantity: 1) }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { submission.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
    end

    # Each refused statement in its own savepoint (it aborts the transaction).
    def in_savepoint(&block) = -> { ActiveRecord::Base.transaction(requires_new: true, &block) }

    it "refuses UPDATE and DELETE in the database" do
      expect(&in_savepoint { StockCountSubmission.where(id: submission.id).update_all(counted_quantity: 1) })
        .to raise_error(ActiveRecord::StatementInvalid, /append-only/)
      expect(&in_savepoint { StockCountSubmission.where(id: submission.id).delete_all })
        .to raise_error(ActiveRecord::StatementInvalid, /append-only/)
      expect(submission.reload.counted_quantity).to eq(18)
    end

    it "refuses a row that does not match its item, count or warehouse" do
      other_warehouse = business.warehouses.create!(name: "Other")
      attrs = submission.attributes.except("id", "created_at").merge("revision" => 9, "warehouse_id" => other_warehouse.id)
      expect(&in_savepoint { StockCountSubmission.insert!(attrs) }).to raise_error(ActiveRecord::StatementInvalid, /does not match/)
    end

    it "keeps a count holding history from being hard-deleted" do
      expect(count.reload).not_to be_deletable
      expect(count).to be_cancellable
    end
  end

  describe "inventory movements while the count is open" do
    let(:count) { new_count }

    it "are never blocked — before or after a product is counted — and the baselines stay correct" do
      submit_count(count, counter, wax, 5)                              # counted, then moved
      expect(issue!(wax, 2)).to be_issued
      receive!(wax, 1)
      expect(adjust!(wax, -1)).to be_persisted
      expect(item_of(count, wax)).to have_attributes(system_quantity: 5, difference: 0)

      issue!(shampoo, 2)                                                # moved, then counted
      outcome = submit_count(count, counter, shampoo, 17)
      expect(outcome.submission).to have_attributes(system_quantity: 18, difference: -1)
      expect(wax.stock_in(warehouse)).to eq(3)
    end

    it "allow a transfer, a void and a laundry consumption" do
      submit_count(count, counter, shampoo, 19)
      other = business.warehouses.create!(name: "Branch store")
      transfer = business.stock_transfers.build(source_warehouse: warehouse, destination_warehouse: other,
                                                transferred_on: Date.current)
      transfer.items.build(product: shampoo, quantity: 4)
      expect(post_stock_transfer(transfer).ok?).to be(true)
      expect(shampoo.stock_in(warehouse)).to eq(16)

      issue = issue!(shampoo, 1)
      expect(Inventory::DocumentVoider.new(issue, user: owner, reason: "Wrong product").call).to be_ok
      expect(shampoo.stock_in(warehouse)).to eq(16)

      laundry = create(:branch, business: business, branch_type: "laundry")
      # Laundry consumes only from the warehouse associated with its location (2026-12-03).
      warehouse.update!(kind: "branch", branch: laundry, associated_branch: laundry)
      batch   = Laundry::LaundryBatchService.create(actor: owner, laundry_branch_id: laundry.id,
                                                    towel_type_id: business.towel_types.create!(name: "Bath").id).batch
      expect(Laundry::BatchMaterialConsumer.new(batch, warehouse).call(product: shampoo, quantity: 2)).to be_ok
      expect(shampoo.stock_in(warehouse)).to eq(14)

      # Counted before all of it: the recorded discrepancy is unchanged; a
      # product counted after it compares to the stock at that point.
      expect(item_of(count, shampoo)).to have_attributes(system_quantity: 20, difference: -1)
      submit_count(count, counter, wax, 5)
      expect(item_of(count, wax)).to have_attributes(system_quantity: 5, difference: 0)
    end
  end

  describe "finalization from the recorded discrepancies" do
    it "posts −2 and leaves 15 when 3 are issued after a count of 18 against 20" do
      count = new_count
      submit_count(count, counter, shampoo, 18)                         # system 20 → difference −2
      issue!(shampoo, 3)                                                # after the count: 17
      complete_stock_count!(count, counter)

      expect(approve_stock_count(count, approver)).to be_ok
      lines = count.reload.active_stock_adjustment.items.map { |i| [ i.product_id, i.quantity_difference ] }
      expect(lines).to eq([ [ shampoo.id, -2 ] ])
      expect(shampoo.stock_in(warehouse)).to eq(15)                     # never reset to 18, never −5

      expect { approve_stock_count(count, approver) }.not_to change(InventoryMovement, :count)
      expect(count.reload.stock_adjustments.count).to eq(1)
    end

    it "posts the latest submission's discrepancy when a quantity was changed" do
      count = new_count
      submit_count(count, counter, shampoo, 18)
      update_count!(count, counter, shampoo, 19)
      complete_stock_count!(count, counter)
      approve_stock_count(count, approver)
      expect(count.reload.active_stock_adjustment.items.map(&:quantity_difference)).to eq([ -1 ])
      expect(shampoo.stock_in(warehouse)).to eq(19)
    end

    it "cancelling a count with history changes no inventory and keeps every submission" do
      count = new_count
      submit_count(count, counter, shampoo, 18)
      result = nil
      expect do
        result = Inventory::StockCountRemoval.new(stock_count_id: count.id, actor: counter, reason: "Restarting").cancel!
      end.not_to change(InventoryMovement, :count)
      expect(result).to be_ok
      expect(count.reload).to be_cancelled
      expect(StockCountSubmission.where(stock_count: count).count).to eq(1)
      expect(shampoo.stock_in(warehouse)).to eq(20)
    end
  end
end
