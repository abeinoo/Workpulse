require "rails_helper"

# Warehouse Access hardening, Phase 2 (C): the posting / approval /
# confirmation services enforce warehouse reach and business scope
# themselves (Inventory::WarehouseReach — the controllers' own rule), so a
# service called outside its controller is never a bypass. Each example acts
# as a user with every inventory permission but reach to OTHER only, on a
# document in MAIN.
# Per-permission warehouse scopes (2026-11-27, the only source of warehouse
# access): the same examples run for both scopes a role can configure (bottom
# of this file) — Selected Warehouses and Branch Warehouse, set on every
# inventory permission — so every service enforces the role's scope.
RSpec.shared_examples "service-level warehouse reach" do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:branch)  { business.branches.create!(name: "Nasr City", active: true) }
  let!(:main_wh)  { branch_warehouse_for(branch, name: "Main") } # the branch's own warehouse
  let!(:other_wh) { business.warehouses.create!(name: "Other") }
  let!(:product) do
    business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10)
  end
  let(:denied) { I18n.t("inventory.errors.warehouse_not_accessible") }

  # Every inventory permission; each including group limits the reach to
  # OTHER in its own way (`outsider`).
  let(:every_inventory_permission) do
    # (+ stock_transfers: manage_stock_transfers requires view_stock_transfers since 2026-11-29)
    PermissionRole::PERMISSION_GROUPS.values_at(:inventory, :stock_issues, :stock_transfers).flatten
  end

  before do
    receipt = business.goods_receipts.build(warehouse: main_wh, received_on: Date.current)
    receipt.items.build(product: product, quantity: 10, unit_cost: 10)
    Inventory::GoodsReceiptPoster.new(receipt).call
  end

  def draft_issue(status = :draft)
    issue = business.stock_issues.build(warehouse: main_wh, branch: branch, issued_on: Date.current, created_by: owner)
    issue.items.build(product: product, quantity: 1)
    save_stock_issue_in_status!(issue, status)
  end

  describe Inventory::WarehouseReach do
    let(:perms) { InventoryScopeHelpers::INVENTORY_VIEW_PERMISSIONS + %w[manage_inventory] }

    it "passes the owner for every warehouse of their business, never another business's" do
      foreign = create(:business).warehouses.create!(name: "Foreign")
      expect(described_class.permits?(owner, main_wh, other_wh, permissions: perms)).to be(true)
      expect(described_class.permits?(owner, foreign, permissions: perms)).to be(false)
    end

    it "passes a scoped user only inside their reach" do
      expect(described_class.permits?(outsider, other_wh, permissions: perms)).to be(true)
      expect(described_class.permits?(outsider, main_wh, permissions: perms)).to be(false)
      expect(described_class.permits?(outsider, other_wh, main_wh, permissions: perms)).to be(false)
    end

    it "fails closed with no actor or no warehouse" do
      expect(described_class.permits?(nil, main_wh, permissions: perms)).to be(false)
      expect(described_class.permits?(owner, permissions: perms)).to be(false)
      expect(described_class.permits?(owner, allow_none: true, permissions: perms)).to be(true)
      expect(described_class.permits?(outsider, allow_none: true, permissions: perms)).to be(false)
    end

    # Permission-level warehouse scopes (2026-11-26): every check names the
    # permission(s) it is about, so a configured scope can never be skipped.
    it "refuses a check that names no permission" do
      expect { described_class.permits?(owner, main_wh) }.to raise_error(ArgumentError, /permissions/)
      expect { described_class.permits?(owner, main_wh, permissions: []) }.to raise_error(ArgumentError, /permission/)
    end
  end

  describe "Stock Issues" do
    it "refuses a draft" do
      issue = business.stock_issues.build(warehouse: main_wh, branch: branch, issued_on: Date.current)
      issue.items.build(product: product, quantity: 1)
      expect { expect(Inventory::StockIssueDraftService.new(issue, actor: outsider).call).not_to be_ok }
        .not_to change(StockIssue, :count)
    end

    it "refuses submission, approval, rejection, confirmation and cancellation" do
      expect(Inventory::StockIssueSubmission.new(stock_issue_id: draft_issue.id, actor: outsider).call.error).to eq(denied)

      pending = draft_issue(:pending_approval)
      approval = Inventory::StockIssueApproval.new(stock_issue_id: pending.id, actor: outsider)
      expect(approval.approve!.error).to eq(denied)
      expect(approval.reject!(reason: "no").error).to eq(denied)

      approved = draft_issue(:approved)
      expect { Inventory::StockIssueConfirmationService.new(stock_issue_id: approved.id, actor: outsider).call }
        .not_to change(InventoryMovement, :count)
      expect(Inventory::StockIssueCancellation.new(stock_issue_id: approved.id, actor: outsider, reason: "x").call.error)
        .to eq(denied)
      expect(approved.reload).to be_approved
    end

    it "refuses an edit, and an edit moving an issue into an unreachable warehouse" do
      expect(Inventory::StockIssueEditor.new(stock_issue_id: draft_issue.id, actor: outsider, attributes: {}).call.error)
        .to eq(denied)

      # A submitted warehouse is never followed: the source warehouse is not
      # editable (branch-warehouse rule), so an edit cannot move the issue.
      mine = business.stock_issues.build(warehouse: other_wh, branch: branch, issued_on: Date.current, created_by: outsider)
      mine.save!
      Inventory::StockIssueEditor.new(stock_issue_id: mine.id, actor: outsider, attributes: { warehouse_id: main_wh.id }).call
      expect(mine.reload.warehouse).to eq(other_wh)
    end

    it "refuses a void" do
      issued = draft_issue(:issued)
      expect { Inventory::DocumentVoider.new(issued, user: outsider, reason: "x").call }
        .not_to change(InventoryMovement, :count)
      expect(issued.reload.voided_at).to be_nil
    end

    it "refuses an import into an unreachable warehouse" do
      importer = Inventory::Imports::StockIssueImporter.new(business, [], warehouse: main_wh, user: outsider)
      expect { importer.call }.to raise_error(Inventory::WarehouseReach::Denied)
    end
  end

  describe "Goods Receipts" do
    let(:draft_receipt) do
      business.goods_receipts.build(warehouse: main_wh, received_on: Date.current).tap do |r|
        r.items.build(product: product, quantity: 1, unit_cost: 10)
        r.save!
      end
    end

    it "refuses a draft, submission, approval, confirmation, posting and void" do
      fresh = business.goods_receipts.build(warehouse: main_wh, received_on: Date.current)
      fresh.items.build(product: product, quantity: 1, unit_cost: 10)
      expect(Inventory::GoodsReceiptDraftService.new(fresh, actor: outsider).call).not_to be_ok

      approval = Inventory::GoodsReceiptApproval.new(goods_receipt_id: draft_receipt.id, actor: outsider)
      expect(approval.submit!.error).to eq(denied)
      expect(approval.approve!.error).to eq(denied)
      expect(Inventory::GoodsReceiptConfirmationService.new(goods_receipt_id: draft_receipt.id, actor: outsider).call.error)
        .to eq(denied)
      expect { expect(Inventory::GoodsReceiptPoster.new(draft_receipt, actor: outsider).call).not_to be_ok }
        .not_to change(InventoryMovement, :count)
      expect(Inventory::GoodsReceiptVoider.new(goods_receipt_id: draft_receipt.id, actor: outsider, reason: "x").call.error)
        .to eq(denied)
      expect(draft_receipt.reload.voided_at).to be_nil
    end
  end

  describe "Stock Transfers and Adjustments" do
    # The transfer workflow checks reach itself: approval, edit, rejection and
    # cancellation BOTH ends; a draft / submission the DESTINATION only (the
    # source any operational warehouse of the business — owner decision
    # 2026-11-29). Posting happens only inside approval, never on its own.
    it "refuses every transfer workflow step touching an unreachable warehouse" do
      add_inventory_permissions!(outsider, *PermissionRole::PERMISSION_GROUPS[:stock_transfers], warehouses: [ other_wh ])
      result = Inventory::StockTransferDraftService.new(
        actor: outsider,
        attributes: { source_warehouse_id: other_wh.id, destination_warehouse_id: main_wh.id,
                      items_attributes: [ { product_id: product.id, quantity: 1 } ] }
      ).call
      expect(result).not_to be_ok
      expect(result.error).to eq(denied)
      expect(StockTransfer.count).to eq(0)

      # Into a reachable destination, from any warehouse of the business: a draft (no stock moves).
      into_reach = Inventory::StockTransferDraftService.new(
        actor: outsider,
        attributes: { source_warehouse_id: main_wh.id, destination_warehouse_id: other_wh.id,
                      items_attributes: [ { product_id: product.id, quantity: 1 } ] }
      ).call
      expect(into_reach).to be_ok
      expect(into_reach.transfer).to be_draft

      pending = business.stock_transfers.build(source_warehouse: main_wh, destination_warehouse: other_wh, created_by: owner)
      pending.items.build(product: product, quantity: 1)
      save_stock_transfer_in_status!(pending, :pending_approval, actor: owner)

      expect do
        expect(Inventory::StockTransferApproval.new(stock_transfer_id: pending.id, actor: outsider).call.error).to eq(denied)
        expect(Inventory::StockTransferEditor.new(stock_transfer_id: pending.id, actor: outsider,
                                                  attributes: { notes: "x" }).call.error).to eq(denied)
        expect(Inventory::StockTransferRejection.new(stock_transfer_id: pending.id, actor: outsider, reason: "x").call.error).to eq(denied)
        expect(Inventory::StockTransferCancellation.new(stock_transfer_id: pending.id, actor: outsider, reason: "x").call.error).to eq(denied)
      end.not_to change(InventoryMovement, :count)
      expect(pending.reload).to be_pending_approval
    end

    it "refuses an adjustment in an unreachable warehouse" do
      adjustment = business.stock_adjustments.build(warehouse: main_wh, adjusted_on: Date.current, reason: "damaged")
      adjustment.items.build(product: product, quantity_difference: -1)

      expect { expect(Inventory::AdjustmentPoster.new(adjustment, actor: outsider).call).not_to be_ok }
        .not_to change(InventoryMovement, :count)
    end
  end

  describe "Stock Counts" do
    it "refuses creating, recording, completing and approving a count" do
      expect(Inventory::StockCountCreator.new(actor: outsider, warehouse_id: main_wh.id, counted_on: Date.current).call.error)
        .to eq(denied)

      count = Inventory::StockCountCreator.new(actor: owner, warehouse_id: main_wh.id, counted_on: Date.current).call.count
      expect(Inventory::StockCountRecorder.new(stock_count_id: count.id, actor: outsider, entries: {}).call.error).to eq(denied)
      expect(Inventory::StockCountCompletion.new(stock_count_id: count.id, actor: outsider).call.error).to eq(denied)
      expect(Inventory::StockCountApprover.new(stock_count_id: count.id, actor: outsider).call.error).to eq(denied)
    end
  end

  describe "Purchase Requests" do
    it "does not find a request outside the actor's warehouse scope (as PurchaseRequestApproval)" do
      request = business.purchase_requests.create!(warehouse: main_wh, created_by: owner,
                                                   items_attributes: [ { product_id: product.id, quantity: 1, unit_price: 10 } ])

      expect { Inventory::PurchaseRequestCancellation.new(purchase_request_id: request.id, actor: outsider, reason: "x").call }
        .to raise_error(ActiveRecord::RecordNotFound)
      expect { Inventory::PurchaseRequestUpdater.new(request.id, actor: outsider, attributes: {}).call }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe "Branch supply" do
    it "refuses linking a branch to an unreachable warehouse" do
      result = Inventory::WarehouseSupplyAssigner.new(branch_id: branch.id, warehouse_id: main_wh.id,
                                                      active: true, actor: outsider).call
      expect(result.error).to eq(denied)
      expect(WarehouseBranchSupply.count).to eq(0)
    end
  end

  describe "cross-business" do
    it "never finds another business's document" do
      stranger = create(:user, :owner, business: create(:business))
      expect { Inventory::StockIssueSubmission.new(stock_issue_id: draft_issue.id, actor: stranger).call }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end
end

RSpec.describe "Service-level warehouse reach" do
  # Every inventory permission scoped to Selected Warehouses = [OTHER].
  context "limited by a Selected Warehouses scope" do
    it_behaves_like "service-level warehouse reach" do
      let(:outsider) { user_with_stock_permissions(business, *every_inventory_permission, warehouses: [ other_wh ]) }
    end
  end

  # Every inventory permission scoped to Branch Warehouse; the holder's shift
  # is at OTHER's branch.
  context "limited by a Branch Warehouse scope" do
    it_behaves_like "service-level warehouse reach" do
      let!(:other_branch) { business.branches.create!(name: "Other Branch", active: true) }
      let!(:other_wh)     { branch_warehouse_for(other_branch, name: "Other") }
      let(:outsider) do
        permissions = every_inventory_permission + PermissionRole::PERMISSION_GROUPS[:stock_transfers]
        role = scoped_inventory_role(business, permissions, scope: "branch_warehouse")
        create(:user, business: business).tap do |u|
          u.update_column(:permission_role_id, role.id)
          create(:shift_assignment, user: u, branch: other_branch)
        end
      end

      it "reaches exactly today's shift branch warehouse, for each permission on its own" do
        expect(outsider.inventory_warehouse_ids(*Inventory::WarehousePermissions::RECEIPTS_VISIBLE)).to eq([ other_wh.id ])
        expect(outsider.inventory_warehouse_ids(:approve_stock_issues)).to eq([ other_wh.id ])
      end
    end
  end
end
