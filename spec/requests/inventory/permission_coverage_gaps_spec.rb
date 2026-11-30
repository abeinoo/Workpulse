require "rails_helper"

# P4 (2026-11-28) — the inventory authorization paths the audit found without
# boundary coverage. Tests only: every scenario uses real role grants and
# per-permission warehouse scopes; every refusal is checked against the user
# who actually made the request (act_as / request_as) and against unchanged
# records — document state, stock movements, rows — never a redirect alone.
#
# Warehouses: A + A2 are inside the scoped users' scope, B + B2 outside, F + F2
# belong to another business.
RSpec.describe "Inventory permission coverage gaps (P4)", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:other_owner) { create(:user, :owner, business: other) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:a)  { branch_warehouse_for(shubra, name: "WH A") }
  let!(:a2) { business.warehouses.create!(name: "WH A2", kind: "central") }
  let!(:b)  { branch_warehouse_for(nasr, name: "WH B") }
  let!(:b2) { business.warehouses.create!(name: "WH B2") }
  let!(:far) { create(:branch, business: other, name: "Far", branch_type: "sales") }
  let!(:f)  { branch_warehouse_for(far, name: "WH F") }
  let!(:f2) { other.warehouses.create!(name: "WH F2", kind: "central") }
  let!(:product)  { business.products.create!(name: "Gel", sku: "GAP-1", initial_cost_price: 10, average_cost_price: 10) }
  let!(:fproduct) { other.products.create!(name: "Far Gel", sku: "GAP-F", initial_cost_price: 10, average_cost_price: 10) }

  before do
    [ [ business, product, [ a, a2, b, b2 ] ], [ other, fproduct, [ f, f2 ] ] ].each do |owning, item, warehouses|
      warehouses.each do |warehouse|
        receipt = owning.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
        receipt.items.build(product: item, quantity: 40, unit_cost: 10)
        expect(Inventory::GoodsReceiptPoster.new(receipt).call).to be_ok
      end
    end
  end

  # A role whose permissions all select `warehouses` (each its own scope).
  def scoped_user(*permissions, warehouses: [ a, a2 ])
    user_with_stock_permissions(business, *permissions, warehouses: warehouses)
  end

  def act_as(user)
    sign_out :user
    sign_in user
    get root_path
    expect(controller.current_user).to eq(user)
  end

  def request_as(user, verb, path, params = {})
    public_send(verb, path, params: params)
    expect(controller.current_user).to eq(user), "the request did not run as the intended user"
  end

  def movements = InventoryMovement.count

  # ── transfer fixtures, through the real workflow services ────────────────
  def transfer_from(source, destination, creator = owner, owning = business, item = product)
    drafted = Inventory::StockTransferDraftService.new(actor: creator, attributes: {
      source_warehouse_id: source.id, destination_warehouse_id: destination.id,
      items_attributes: { "0" => { product_id: item.id, quantity: 4 } }
    }).call
    expect(drafted).to be_ok
    owning.stock_transfers.find(drafted.transfer.id)
  end

  def pending_transfer(source = a, destination = a2, creator: owner, owning: business, item: product)
    transfer_from(source, destination, creator, owning, item).tap do |t|
      expect(Inventory::StockTransferSubmission.new(stock_transfer_id: t.id, actor: creator).call).to be_ok
    end.reload
  end

  # in_transit, then received with a shortfall closed → discrepancy.
  def discrepancy_transfer(source = a, destination = a2, creator: owner, owning: business, item: product)
    t = pending_transfer(source, destination, creator: creator, owning: owning, item: item)
    expect(Inventory::StockTransferApproval.new(stock_transfer_id: t.id, actor: creator).call).to be_ok
    expect(Inventory::StockTransferDispatch.new(stock_transfer_id: t.id, actor: creator).call).to be_ok
    received = Inventory::StockTransferReceiving.new(stock_transfer_id: t.id, actor: creator, quantities: { t.items.first.id.to_s => "1" },
                                                     notes: nil, close_shortfall: "1").call
    expect(received).to be_ok
    t.reload.tap { expect(_1).to be_discrepancy }
  end

  # A posted transfer of the older direct workflow (posted at approval).
  def direct_posted_transfer(source = a, destination = a2, owning: business, item: product)
    t = owning.stock_transfers.build(source_warehouse: source, destination_warehouse: destination, transferred_on: Date.current)
    t.items.build(product: item, quantity: 2)
    save_stock_transfer_in_status!(t, :approved).reload.tap { expect(_1).to be_approved }
  end

  def transfer_state(t)
    t = StockTransfer.find(t.id)
    [ t.status, t.voided_at, t.notes, t.items.order(:id).map { |i| [ i.product_id, i.requested_quantity.to_d, i.quantity.to_d ] } ]
  end

  # ── 1. Stock transfers — edit pending ─────────────────────────────────────
  describe "stock transfers — edit pending (edit_pending_stock_transfers, both ends in its own scope)" do
    let!(:transfer) { pending_transfer }

    def edit_params(t, quantity: "7", notes: "edited")
      { stock_transfer: { notes: notes, items_attributes: { "0" => { id: t.items.first.id, product_id: product.id, quantity: quantity } } } }
    end

    it "lets an editor whose own scope holds both ends change the pending transfer" do
      editor = scoped_user(:view_stock_transfers, :edit_pending_stock_transfers)
      act_as editor
      request_as(editor, :patch, inventory_stock_transfer_path(transfer), edit_params(transfer))
      t = StockTransfer.find(transfer.id)
      expect(t.notes).to eq("edited")
      expect(t.items.first.quantity.to_d).to eq(7)            # the edited quantity
      expect(t.items.first.requested_quantity.to_d).to eq(4)  # the original request, kept as submitted
      expect(t).to be_pending_approval
    end

    it "refuses — and changes nothing — when the destination is outside the scope, the permission is only create, or the transfer is elsewhere" do
      before = transfer_state(transfer)
      [ scoped_user(:view_stock_transfers, :edit_pending_stock_transfers, warehouses: [ a ]),            # destination A2 outside
        scoped_user(:view_stock_transfers, :create_stock_transfers),                                    # create ≠ edit pending
        scoped_user(:view_stock_transfers, :approve_stock_transfers) ].each do |user|                   # approve ≠ edit pending
        act_as user
        request_as(user, :patch, inventory_stock_transfer_path(transfer), edit_params(transfer))
        expect(transfer_state(transfer)).to eq(before)
      end

      elsewhere = pending_transfer(b, b2)
      elsewhere_before = transfer_state(elsewhere)
      editor = scoped_user(:view_stock_transfers, :edit_pending_stock_transfers)
      act_as editor
      request_as(editor, :patch, inventory_stock_transfer_path(elsewhere), edit_params(elsewhere))
      expect(response).to have_http_status(:not_found)
      expect(transfer_state(elsewhere)).to eq(elsewhere_before)
    end

    it "refuses another business's transfer, and refuses out-of-scope edits in the service itself" do
      foreign = pending_transfer(f, f2, creator: other_owner, owning: other, item: fproduct)
      foreign_before = transfer_state(foreign)
      editor = scoped_user(:view_stock_transfers, :edit_pending_stock_transfers)
      act_as editor
      request_as(editor, :patch, inventory_stock_transfer_path(foreign), edit_params(foreign))
      expect(response).to have_http_status(:not_found)
      expect(transfer_state(foreign)).to eq(foreign_before)

      narrow = scoped_user(:view_stock_transfers, :edit_pending_stock_transfers, warehouses: [ a ])
      before = transfer_state(transfer)
      result = Inventory::StockTransferEditor.new(stock_transfer_id: transfer.id, actor: narrow,
                                                  attributes: edit_params(transfer)[:stock_transfer]).call
      expect(result).not_to be_ok
      expect(transfer_state(transfer)).to eq(before)
    end
  end

  # ── 2. Stock transfers — resolve discrepancy ──────────────────────────────
  describe "stock transfers — resolve discrepancy (resolve_stock_transfer_discrepancies, both ends)" do
    let!(:transfer) { discrepancy_transfer }

    def resolve_params(t) = { resolve: { t.items.first.id => { write_off: "", return_to_source: "3" } }, resolution_reason: "Courier return" }

    it "lets a resolver whose own scope holds both ends settle the shortfall (stock returns to the source)" do
      resolver = scoped_user(:view_stock_transfers, :resolve_stock_transfer_discrepancies)
      source_before = product.stock_in(a)
      act_as resolver
      request_as(resolver, :patch, resolve_inventory_stock_transfer_path(transfer), resolve_params(transfer))
      expect(StockTransfer.find(transfer.id)).to be_received
      expect(product.stock_in(a)).to eq(source_before + 3)
    end

    it "refuses — no status change, no movement — when one end is outside the scope, the permission is only receive, or the transfer is elsewhere" do
      before = [ transfer_state(transfer), movements ]
      [ scoped_user(:view_stock_transfers, :resolve_stock_transfer_discrepancies, warehouses: [ a ]),   # destination A2 outside
        scoped_user(:view_stock_transfers, :receive_stock_transfers) ].each do |user|                   # receive ≠ resolve
        act_as user
        request_as(user, :patch, resolve_inventory_stock_transfer_path(transfer), resolve_params(transfer))
        expect([ transfer_state(transfer), movements ]).to eq(before)
      end

      elsewhere = discrepancy_transfer(b, b2)
      elsewhere_before = [ transfer_state(elsewhere), movements ]
      resolver = scoped_user(:view_stock_transfers, :resolve_stock_transfer_discrepancies)
      act_as resolver
      request_as(resolver, :patch, resolve_inventory_stock_transfer_path(elsewhere), resolve_params(elsewhere))
      expect(response).to have_http_status(:not_found)
      expect([ transfer_state(elsewhere), movements ]).to eq(elsewhere_before)
    end

    it "refuses another business's transfer, and out-of-scope resolution in the service itself" do
      foreign = discrepancy_transfer(f, f2, creator: other_owner, owning: other, item: fproduct)
      foreign_before = [ transfer_state(foreign), movements ]
      resolver = scoped_user(:view_stock_transfers, :resolve_stock_transfer_discrepancies)
      act_as resolver
      request_as(resolver, :patch, resolve_inventory_stock_transfer_path(foreign), resolve_params(foreign))
      expect(response).to have_http_status(:not_found)
      expect([ transfer_state(foreign), movements ]).to eq(foreign_before)

      narrow = scoped_user(:view_stock_transfers, :resolve_stock_transfer_discrepancies, warehouses: [ a ])
      before = [ transfer_state(transfer), movements ]
      result = Inventory::StockTransferDiscrepancyResolution.new(stock_transfer_id: transfer.id, actor: narrow,
                                                                 entries: { transfer.items.first.id.to_s => { "return_to_source" => "3" } },
                                                                 reason: "Courier return").call
      expect(result).not_to be_ok
      expect([ transfer_state(transfer), movements ]).to eq(before)
    end
  end

  # ── 3. Stock transfers — void ─────────────────────────────────────────────
  describe "stock transfers — void (manage_inventory / manage_stock_transfers, both ends, posted direct transfers only)" do
    let!(:transfer) { direct_posted_transfer }

    def void_params = { void_reason: "Posted twice" }

    it "lets a voider whose own scope holds both ends void a posted transfer, reversing its stock" do
      voider = scoped_user(*inventory_viewer_permissions, :manage_stock_transfers)
      source_before = product.stock_in(a)
      act_as voider
      request_as(voider, :patch, void_inventory_stock_transfer_path(transfer), void_params)
      expect(StockTransfer.find(transfer.id).voided_at).to be_present
      expect(product.stock_in(a)).to eq(source_before + 2)
    end

    it "refuses — no void, no movement — with one end outside the scope, with a non-void transfer permission, or elsewhere" do
      before = [ transfer_state(transfer), movements ]
      [ scoped_user(*inventory_viewer_permissions, :manage_stock_transfers, warehouses: [ a ]),                     # destination A2 outside
        scoped_user(:view_stock_transfers, :approve_stock_transfers, :dispatch_stock_transfers) ].each do |user| # not void permissions
        act_as user
        request_as(user, :patch, void_inventory_stock_transfer_path(transfer), void_params)
        expect([ transfer_state(transfer), movements ]).to eq(before)
      end

      elsewhere = direct_posted_transfer(b, b2)
      elsewhere_before = [ transfer_state(elsewhere), movements ]
      voider = scoped_user(*inventory_viewer_permissions, :manage_stock_transfers)
      act_as voider
      request_as(voider, :patch, void_inventory_stock_transfer_path(elsewhere), void_params)
      expect([ transfer_state(elsewhere), movements ]).to eq(elsewhere_before)
    end

    it "refuses another business's transfer" do
      foreign = direct_posted_transfer(f, f2, owning: other, item: fproduct)
      foreign_before = [ transfer_state(foreign), movements ]
      voider = scoped_user(*inventory_viewer_permissions, :manage_stock_transfers)
      act_as voider
      request_as(voider, :patch, void_inventory_stock_transfer_path(foreign), void_params)
      expect(response).to have_http_status(:not_found)
      expect([ transfer_state(foreign), movements ]).to eq(foreign_before)
    end

    it "never voids a transfer of the transit workflow, in any state — not even for the owner" do
      in_transit = pending_transfer.tap do |t|
        expect(Inventory::StockTransferApproval.new(stock_transfer_id: t.id, actor: owner).call).to be_ok
        expect(Inventory::StockTransferDispatch.new(stock_transfer_id: t.id, actor: owner).call).to be_ok
      end
      [ pending_transfer, in_transit.reload, discrepancy_transfer ].each do |t|
        before = [ transfer_state(t), movements ]
        expect(StockTransferPolicy.new(owner, t).void?).to be(false), t.status
        act_as owner
        request_as(owner, :patch, void_inventory_stock_transfer_path(t), void_params)
        expect([ transfer_state(t), movements ]).to eq(before), t.status
      end
    end
  end

  # ── 4. Quick Issue — positive path within its own scope ───────────────────
  describe "quick issue (quick_issue_stock, its own scope)" do
    def quick_params(warehouse, quantity: "2")
      { return_to: "/inventory/products",
        quick_issue: { warehouse_id: warehouse.id, product_id: product.id, quantity: quantity, issue_reason: "internal_use" } }
    end

    it "issues from a warehouse inside quick_issue_stock's own scope — posted at once, from that warehouse" do
      quick = scoped_user(:quick_issue_stock, warehouses: [ a ])
      before = product.stock_in(a)
      act_as quick
      expect { request_as(quick, :post, inventory_quick_issue_path, quick_params(a)) }.to change(StockIssue, :count).by(1)
      issue = StockIssue.order(:id).last
      expect(issue).to be_issued
      expect(issue).to be_quick_issue
      expect(issue.warehouse).to eq(a)
      expect(product.stock_in(a)).to eq(before - 2)
    end

    it "refuses — no issue, no movement — outside its scope, when only another permission's scope reaches the warehouse, or when the company setting is off" do
      quick = scoped_user(:quick_issue_stock, warehouses: [ a ])
      wide_viewer = user_with_stock_permissions(business, :quick_issue_stock, :view_stock_issues, :create_stock_issues).tap do |u|
        select_warehouses!(u.permission_role, [ a ], permissions: %w[quick_issue_stock])
        select_warehouses!(u.permission_role, [ a, b ], permissions: %w[view_stock_issues create_stock_issues])
      end

      [ [ quick, b ], [ wide_viewer, b ] ].each do |user, warehouse|
        act_as user
        expect { request_as(user, :post, inventory_quick_issue_path, quick_params(warehouse)) }
          .not_to(change { [ StockIssue.count, movements ] })
      end

      business.update_column(:settings, (business.settings || {}).merge(Business::QUICK_ISSUE_ENABLED_SETTING => false))
      act_as quick
      expect { request_as(quick, :post, inventory_quick_issue_path, quick_params(a)) }.not_to(change { [ StockIssue.count, movements ] })
    end

    it "refuses another business's warehouse" do
      quick = scoped_user(:quick_issue_stock, warehouses: [ a ])
      act_as quick
      expect { request_as(quick, :post, inventory_quick_issue_path, quick_params(f)) }.not_to(change { [ StockIssue.count, movements ] })
    end
  end

  # ── 5. Opening stock on product import (manage_inventory's own scope) ─────
  describe "product import opening stock (manage_inventory, PRODUCT_IMPORT scope)" do
    def upload(warehouse_id, sku: "NEW-1")
      csv = "Product Name,SKU,Initial Cost,Current Stock\nNew Widget,#{sku},5,3\n"
      { file: Rack::Test::UploadedFile.new(StringIO.new(csv), "text/csv", original_filename: "products.csv"), warehouse_id: warehouse_id }
    end

    it "posts the opening balance into a warehouse inside manage_inventory's own scope" do
      importer = scoped_user(*inventory_viewer_permissions, :manage_inventory, warehouses: [ a2 ])
      act_as importer
      request_as(importer, :post, run_import_inventory_products_path, upload(a2.id))
      imported = business.products.find_by!(sku: "NEW-1")
      expect(imported.stock_in(a2)).to eq(3)
    end

    it "never posts opening stock outside that scope or into another business — the warehouse is dropped" do
      importer = scoped_user(*inventory_viewer_permissions, :manage_inventory, warehouses: [ a2 ])
      act_as importer
      [ b2.id, f2.id ].each_with_index do |warehouse_id, index|
        expect { request_as(importer, :post, run_import_inventory_products_path, upload(warehouse_id, sku: "OUT-#{index}")) }
          .not_to change(InventoryMovement, :count)
      end
      # Observed (current behaviour): the out-of-scope warehouse is silently
      # ignored and the products are created without any opening stock.
      expect(business.products.where(sku: %w[OUT-0 OUT-1]).count).to eq(2)
    end

    it "gives no opening stock to manage_products alone (catalogue only, no warehouse)" do
      cataloguer = scoped_user(*inventory_viewer_permissions, :view_products, :manage_products, warehouses: [ a2 ])
      act_as cataloguer
      expect { request_as(cataloguer, :post, run_import_inventory_products_path, upload(a2.id, sku: "CAT-1")) }
        .not_to change(InventoryMovement, :count)
    end

    it "is refused by the importer itself for an out-of-scope warehouse — nothing imported at all" do
      importer = scoped_user(*inventory_viewer_permissions, :manage_inventory, warehouses: [ a2 ])
      csv = "Product Name,SKU,Initial Cost,Current Stock\nDirect Widget,DIR-1,5,3\n"
      result = nil
      expect { result = Inventory::Imports::ProductImporter.new(business, csv, warehouse: b2, user: importer).call }
        .not_to(change { [ Product.count, InventoryMovement.count ] })
      expect(result).not_to be_ok
      expect(result.opening_errors).to be_present
    end
  end

  # ── 6. Stock issue import — out of scope ──────────────────────────────────
  describe "stock issue import (create_stock_issues, its own scope)" do
    def upload(warehouse_id, csv: "SKU,Quantity\n#{product.sku},1\n", extra: {})
      { file: Rack::Test::UploadedFile.new(StringIO.new(csv), "text/csv", original_filename: "issue.csv"), warehouse_id: warehouse_id }.merge(extra)
    end

    it "imports into a warehouse inside create_stock_issues' own scope (pending approval, no stock deducted)" do
      creator = scoped_user(:view_stock_issues, :create_stock_issues, warehouses: [ a ])
      act_as creator
      expect { request_as(creator, :post, run_import_inventory_stock_issues_path, upload(a.id)) }
        .to change(StockIssue, :count).by(1).and(not_change(InventoryMovement, :count))
      expect(StockIssue.order(:id).last).to have_attributes(warehouse_id: a.id, status: "pending_approval")
    end

    it "refuses a warehouse outside the scope, another business's warehouse, and a scope that only View covers — nothing created" do
      creator = scoped_user(:view_stock_issues, :create_stock_issues, warehouses: [ a ])
      wide_viewer = user_with_stock_permissions(business, :view_stock_issues, :create_stock_issues).tap do |u|
        select_warehouses!(u.permission_role, [ a, b ], permissions: %w[view_stock_issues])
        select_warehouses!(u.permission_role, [ a ], permissions: %w[create_stock_issues])
      end
      [ [ creator, b.id ], [ creator, f.id ], [ wide_viewer, b.id ] ].each do |user, warehouse_id|
        act_as user
        expect { request_as(user, :post, run_import_inventory_stock_issues_path, upload(warehouse_id)) }
          .not_to(change { [ StockIssue.count, StockIssueImportBatch.count, movements ] })
        expect(response).to redirect_to(import_inventory_stock_issues_path)
      end
    end

    it "is refused by the importer itself for an out-of-scope warehouse" do
      creator = scoped_user(:view_stock_issues, :create_stock_issues, warehouses: [ a ])
      rows = [ { "sku" => product.sku, "quantity" => "1" } ]
      expect { Inventory::Imports::StockIssueImporter.new(business, rows, warehouse: b, user: creator).call }
        .to raise_error(Inventory::WarehouseReach::Denied)
      expect(StockIssue.where(warehouse: b)).to be_empty
    end

    it "keeps an import batch of another warehouse out of reach (resolve rows / complete)" do
      act_as owner
      request_as(owner, :post, run_import_inventory_stock_issues_path,
                 upload(b.id, csv: "SKU,Quantity\n#{product.sku},1\nNO-SUCH-SKU,1\n", extra: { allow_partial: "1" }))
      batch = StockIssueImportBatch.order(:id).last
      expect(batch.warehouse_id).to eq(b.id)
      batch_before = batch.reload.attributes.except("updated_at")

      creator = scoped_user(:view_stock_issues, :create_stock_issues, warehouses: [ a ])
      act_as creator
      request_as(creator, :get, inventory_stock_issue_import_batch_path(batch))
      expect(response).to redirect_to(root_path)
      request_as(creator, :patch, complete_inventory_stock_issue_import_batch_path(batch))
      expect(response).to redirect_to(root_path)
      expect(batch.reload.attributes.except("updated_at")).to eq(batch_before)
    end
  end

  # ── 7. Stock counts — cancel and delete out of scope ──────────────────────
  describe "stock counts — delete a draft and cancel a reopened count (manage_stock_counts, its own scope)" do
    def draft_count(warehouse, owning: business, creator: owner)
      record_stock_count!(business: owning, warehouse: warehouse, counter: creator, lines: [])
    end

    # Approved (stock posted), then reopened → in progress and ever posted: cancellable.
    def reopened_count(warehouse, owning: business, item: product, creator: owner)
      count = record_stock_count!(business: owning, warehouse: warehouse, counter: creator, lines: [ [ item, 39 ] ], complete: true)
      expect(approve_stock_count(count, creator)).to be_ok
      expect(reopen_stock_count(count, creator)).to be_ok
      count.reload.tap { expect(_1).to be_cancellable }
    end

    def count_state(count) = StockCount.where(id: count.id).pick(:status, :cancelled_at)

    it "deletes a draft count inside the scope, and refuses one elsewhere or to an approver-only user — the count stays" do
      counter = scoped_user(*inventory_viewer_permissions, :manage_stock_counts, warehouses: [ a ])
      approver_only = scoped_user(*inventory_viewer_permissions, :post_stock_counts, warehouses: [ a ])
      in_scope = draft_count(a)
      elsewhere = draft_count(b)

      [ [ approver_only, in_scope ], [ counter, elsewhere ] ].each do |user, count|
        act_as user
        request_as(user, :delete, inventory_stock_count_path(count), reason: "Mistake")
        expect(StockCount.exists?(count.id)).to be(true)
      end

      act_as counter
      request_as(counter, :delete, inventory_stock_count_path(in_scope), reason: "Mistake")
      expect(StockCount.exists?(in_scope.id)).to be(false)
    end

    it "cancels a reopened count inside the scope, and refuses one elsewhere, another business's, or to an approver-only user" do
      counter = scoped_user(*inventory_viewer_permissions, :manage_stock_counts, warehouses: [ a ])
      approver_only = scoped_user(*inventory_viewer_permissions, :post_stock_counts, warehouses: [ a ])
      in_scope = reopened_count(a)
      elsewhere = reopened_count(b)
      foreign = reopened_count(f, owning: other, item: fproduct, creator: other_owner)

      [ [ approver_only, in_scope ], [ counter, elsewhere ], [ counter, foreign ] ].each do |user, count|
        before = [ count_state(count), movements ]
        act_as user
        request_as(user, :patch, cancel_inventory_stock_count_path(count), reason: "Recount abandoned")
        expect([ count_state(count), movements ]).to eq(before)
      end

      act_as counter
      request_as(counter, :patch, cancel_inventory_stock_count_path(in_scope), reason: "Recount abandoned")
      expect(StockCount.find(in_scope.id).status).to eq("cancelled")
    end

    it "is refused by the removal service itself for an out-of-scope count" do
      counter = scoped_user(*inventory_viewer_permissions, :manage_stock_counts, warehouses: [ a ])
      draft = draft_count(b)
      reopened = reopened_count(b)
      expect(Inventory::StockCountRemoval.new(stock_count_id: draft.id, actor: counter, reason: "x").delete!).not_to be_ok
      expect(StockCount.exists?(draft.id)).to be(true)
      before = count_state(reopened)
      expect(Inventory::StockCountRemoval.new(stock_count_id: reopened.id, actor: counter, reason: "x").cancel!).not_to be_ok
      expect(count_state(reopened)).to eq(before)
    end
  end
end
