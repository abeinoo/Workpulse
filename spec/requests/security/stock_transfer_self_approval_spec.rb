require "rails_helper"

# DEC-1 (owner decision 2026-12-15): approving a Stock Transfer one created or
# submitted is allowed to the business owner always, and to anyone else only
# with the dedicated self_approve_stock_transfers permission — never inferred
# from approve_stock_transfers or create_stock_transfers. Enforced by the
# approval service (every entry point), the policy (the screen's button) and the
# approvals queue; the audit entry records creator, submitter, approver and the
# basis of a self-approval.
RSpec.describe "Stock transfer self-approval (DEC-1)", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:north)   { create(:branch, business: business, name: "North") }
  let!(:main)    { business.warehouses.create!(name: "Main Depot", kind: "central") }
  let!(:store)   { business.warehouses.create!(name: "North Store", kind: "branch", branch: north) }
  let!(:product) { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 1, average_cost_price: 1) }

  before do
    [ main, store ].each do |w|
      InventoryMovement.create!(business: business, product: product, warehouse: w, direction: :in, reason: :opening_balance,
                                quantity: 100, unit_cost: 1, occurred_on: Date.new(2026, 1, 1))
    end
  end

  # create + approve (+ optionally self-approve) with both warehouses in scope.
  def staff(*extra)
    role = inventory_role!(business, name: "Role #{SecureRandom.hex(3)}",
                                     permissions: %w[view_stock_transfers create_stock_transfers approve_stock_transfers] + extra.map(&:to_s),
                                     warehouses: [ main, store ])
    create(:user, business: business).tap { _1.update_column(:permission_role_id, role.id) }
  end

  def pending_transfer(by)
    t = business.stock_transfers.build(source_warehouse: main, destination_warehouse: store, created_by: by)
    t.items.build(product: product, quantity: 2)
    save_stock_transfer_in_status!(t, :pending_approval, actor: by)
  end

  def approve(transfer, as:) = Inventory::StockTransferApproval.new(stock_transfer_id: transfer.id, actor: as).call
  def approval_audit(transfer) = AuditLog.where(auditable: transfer, action: "approve").sole

  describe "a non-owner without self_approve_stock_transfers" do
    let(:user) { staff }

    it "cannot approve their own transfer — service, policy and the web action refuse it" do
      transfer = pending_transfer(user)

      result = approve(transfer, as: user)
      expect(result.ok).to be(false)
      expect(transfer.reload).to be_pending_approval
      expect(StockTransferPolicy.new(user, transfer).approve?).to be(false)

      sign_in user
      patch approve_inventory_stock_transfer_path(transfer)
      expect(transfer.reload).to be_pending_approval
    end

    it "does not see their own transfer in the approvals queue" do
      own   = pending_transfer(user)
      other = pending_transfer(staff)

      ids = Inventory::PendingStockTransferApprovals.for(user).relation.pluck(:id)
      expect(ids).to include(other.id)
      expect(ids).not_to include(own.id)
    end

    it "can still approve a transfer someone else created" do
      transfer = pending_transfer(staff)

      expect(approve(transfer, as: user).ok).to be(true)
      expect(approval_audit(transfer).metadata).to include("self_approval" => false, "self_approval_basis" => nil,
                                                           "approved_by_id" => user.id)
    end
  end

  describe "a non-owner with self_approve_stock_transfers" do
    let(:user) { staff(:self_approve_stock_transfers) }

    it "may approve their own transfer, recorded as a permission-based self-approval" do
      transfer = pending_transfer(user)

      expect(StockTransferPolicy.new(user, transfer).approve?).to be(true)
      expect(Inventory::PendingStockTransferApprovals.for(user).relation.pluck(:id)).to include(transfer.id)
      expect(approve(transfer, as: user).ok).to be(true)

      metadata = approval_audit(transfer).metadata
      expect(metadata).to include("self_approval" => true, "self_approval_basis" => "permission",
                                  "created_by_id" => user.id, "submitted_by_id" => user.id, "approved_by_id" => user.id)
    end
  end

  describe "the owner" do
    it "may always approve their own transfer, recorded as an owner self-approval" do
      transfer = pending_transfer(owner)

      expect(StockTransferPolicy.new(owner, transfer).approve?).to be(true)
      expect(approve(transfer, as: owner).ok).to be(true)
      expect(approval_audit(transfer).metadata).to include("self_approval" => true, "self_approval_basis" => "owner",
                                                           "approved_by_id" => owner.id)
    end
  end

  describe "the permission" do
    it "requires approve_stock_transfers and carries no warehouse scope of its own" do
      expect(PermissionRole::PERMISSION_DEPENDENCIES["self_approve_stock_transfers"]).to eq(%w[approve_stock_transfers])
      expect(PermissionRole.warehouse_scopable?("self_approve_stock_transfers")).to be(false)
      expect(PermissionRole::ALL_PERMISSIONS).to include("self_approve_stock_transfers")
    end

    it "is never granted by approve_stock_transfers or create_stock_transfers alone" do
      user = staff
      expect(user.can?(:self_approve_stock_transfers)).to be(false)
      expect(Inventory::StockTransferAuthorization.self_approval_basis(user)).to be_nil
    end
  end
end
