require "rails_helper"

# Bug (2026-11-29): an approver with Approve Stock Transfers on a Branch
# Warehouse scope could never approve. Branch Warehouse resolved correctly (the
# branch warehouse of today's shift branch) — but approval required BOTH ends
# inside the approve scope (P5.1), and that scope only ever holds ONE warehouse.
#
# Owner decision 2026-11-29 (every scope type): approving a via-transit
# transfer needs the DESTINATION in the approve scope (approval is a decision;
# the source side keeps control through Dispatch). A direct (legacy) transfer,
# whose approval posts both legs at once, still needs BOTH ends. Dispatch,
# receipt, creation, pending edits, rejection and cancellation are unchanged.
RSpec.describe "Stock transfer approval — Branch Warehouse scope", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:central)   { business.warehouses.create!(name: "Central Depot", kind: "central") }
  let!(:shubra_wh) { business.warehouses.create!(name: "Shubra Store", kind: "branch", branch: shubra) }
  let!(:nasr_wh)   { business.warehouses.create!(name: "Nasr Store", kind: "branch", branch: nasr) }
  let!(:product)   { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10) }
  let(:other)        { create(:business) }
  let!(:other_owner) { create(:user, :owner, business: other) }

  before do
    [ central, shubra_wh, nasr_wh ].each do |w|
      InventoryMovement.create!(business: business, product: product, warehouse: w, direction: :in, reason: :opening_balance,
                                quantity: 50, unit_cost: 10, occurred_on: Date.new(2026, 1, 1))
    end
  end

  def role_user(permissions, scope:, warehouses: [], shift_at: nil, owning: business)
    perms = permissions.map(&:to_s)
    role = inventory_role!(owning, name: "R#{SecureRandom.hex(3)}", permissions: perms,
                                   permission_scopes: (scope == "branch_warehouse" ? perms.index_with { "branch_warehouse" } : {}),
                                   warehouses: warehouses)
    create(:user, business: owning).tap do |u|
      u.update_column(:permission_role_id, role.id)
      create(:shift_assignment, user: u, branch: shift_at) if shift_at
    end
  end

  # The reported configuration: Approve Stock Transfers (+ its view) on Branch
  # Warehouse, with a shift at Shubra.
  let(:approver) { role_user(%i[view_stock_transfers approve_stock_transfers], scope: "branch_warehouse", shift_at: shubra) }

  def pending(from, to, mode: "via_transit", owning: business, creator: owner)
    t = owning.stock_transfers.build(source_warehouse: from, destination_warehouse: to, created_by: creator, posting_mode: mode)
    t.items.build(product: owning.products.first || product, quantity: 2)
    save_stock_transfer_in_status!(t, :pending_approval, actor: creator)
  end

  def approve_as(user, transfer)
    sign_in user
    patch approve_inventory_stock_transfer_path(transfer)
  end

  def inbox(user) = Inventory::PendingStockTransferApprovals.for(User.find(user.id)).relation.pluck(:id)

  describe "Branch Warehouse resolution (unchanged — the existing resolver)" do
    it "resolves to the branch warehouse of today's shift branch, and to nothing without an applicable shift" do
      expect(User.find(approver.id).inventory_warehouse_ids(:approve_stock_transfers)).to eq([ shubra_wh.id ])

      no_shift = role_user(%i[view_stock_transfers approve_stock_transfers], scope: "branch_warehouse")
      expect(User.find(no_shift.id).inventory_warehouse_ids(:approve_stock_transfers)).to eq([])

      nasr.update_column(:branch_manager_id, no_shift.id) # managing a branch grants nothing
      expect(User.find(no_shift.id).inventory_warehouse_ids(:approve_stock_transfers)).to eq([])

      create(:shift_assignment, user: no_shift, branch: nasr, effective_from: 2.months.ago.to_date, effective_to: 1.month.ago.to_date)
      expect(User.find(no_shift.id).inventory_warehouse_ids(:approve_stock_transfers)).to eq([]) # an ended shift
    end
  end

  describe "approving" do
    let!(:into_shubra) { pending(central, shubra_wh) }
    let!(:into_nasr)   { pending(central, nasr_wh) }
    let!(:out_of_shubra) { pending(shubra_wh, central) }

    it "approves a transfer INTO the approver's branch warehouse — by request, audited, nothing moved" do
      expect { approve_as(approver, into_shubra) }.not_to change(InventoryMovement, :count)
      expect(response).to redirect_to(inventory_stock_transfer_path(into_shubra))
      expect(into_shubra.reload).to be_awaiting_dispatch
      expect(into_shubra.approved_by_id).to eq(approver.id)
      expect(AuditLog.where(auditable: into_shubra, action: "approve", actor_id: approver.id)).to exist
    end

    it "lists exactly the approvable transfers in the approver's Pending Approval inbox" do
      expect(inbox(approver)).to eq([ into_shubra.id ])
      sign_in approver
      get inventory_stock_transfer_approvals_path
      expect(response.body).to include(into_shubra.transfer_number)
      expect(response.body).not_to include(into_nasr.transfer_number, out_of_shubra.transfer_number)
    end

    it "refuses another branch's warehouse (into Nasr) — by request and by the service" do
      approve_as(approver, into_nasr)
      expect(into_nasr.reload).to be_pending_approval
      result = Inventory::StockTransferApproval.new(stock_transfer_id: into_nasr.id, actor: User.find(approver.id)).call
      expect(result).not_to be_ok
      expect(into_nasr.reload).to be_pending_approval
    end

    it "refuses a transfer whose destination is outside the approve scope (out of Shubra into Central)" do
      result = Inventory::StockTransferApproval.new(stock_transfer_id: out_of_shubra.id, actor: User.find(approver.id)).call
      expect(result).not_to be_ok
      expect(out_of_shubra.reload).to be_pending_approval
    end

    it "keeps BOTH ends required for a direct (legacy) transfer, whose approval posts stock" do
      direct = pending(central, shubra_wh, mode: "direct")
      expect(inbox(approver)).not_to include(direct.id)
      expect do
        result = Inventory::StockTransferApproval.new(stock_transfer_id: direct.id, actor: User.find(approver.id)).call
        expect(result).not_to be_ok
      end.not_to change(InventoryMovement, :count)
      expect(direct.reload).to be_pending_approval
    end

    it "refuses an approver whose shift has ended — resolution follows today's shift" do
      ShiftAssignment.where(user_id: approver.id).update_all(effective_from: 2.months.ago.to_date, effective_to: 1.month.ago.to_date)
      result = Inventory::StockTransferApproval.new(stock_transfer_id: into_shubra.id, actor: User.find(approver.id)).call
      expect(result).not_to be_ok
      expect(inbox(approver)).to be_empty
    end
  end

  describe "Selected Warehouses scope (same rule: the destination)" do
    let(:selector) { role_user(%i[view_stock_transfers approve_stock_transfers], scope: "selected_warehouses", warehouses: [ nasr_wh ]) }

    it "approves into a selected warehouse and refuses into any other" do
      into_nasr   = pending(central, nasr_wh)
      into_shubra = pending(central, shubra_wh)
      expect(inbox(selector)).to eq([ into_nasr.id ])
      expect(Inventory::StockTransferApproval.new(stock_transfer_id: into_shubra.id, actor: User.find(selector.id)).call).not_to be_ok
      expect(Inventory::StockTransferApproval.new(stock_transfer_id: into_nasr.id, actor: User.find(selector.id)).call).to be_ok
      expect(into_nasr.reload).to be_awaiting_dispatch
    end
  end

  describe "users without approval permission" do
    it "cannot approve, whatever else they hold on the branch warehouse" do
      transfer = pending(central, shubra_wh)
      creator  = role_user(%i[view_stock_transfers create_stock_transfers dispatch_stock_transfers receive_stock_transfers],
                           scope: "branch_warehouse", shift_at: shubra)
      approve_as(creator, transfer)
      expect(response).to redirect_to(root_path)
      expect(transfer.reload).to be_pending_approval
      expect(inbox(creator)).to be_empty
    end
  end

  describe "business isolation" do
    it "never reaches another business's transfer, even into a same-named branch warehouse" do
      far_branch = create(:branch, business: other, name: "Shubra", branch_type: "sales")
      far_wh     = other.warehouses.create!(name: "Shubra Store", kind: "branch", branch: far_branch)
      far_src    = other.warehouses.create!(name: "Far Central", kind: "central")
      other.products.create!(name: "Soap", sku: "SO-1", initial_cost_price: 1, average_cost_price: 1)
      foreign = pending(far_src, far_wh, owning: other, creator: other_owner)

      approve_as(approver, foreign)
      expect(response).to have_http_status(:not_found).or redirect_to(root_path)
      expect { Inventory::StockTransferApproval.new(stock_transfer_id: foreign.id, actor: User.find(approver.id)).call }
        .to raise_error(ActiveRecord::RecordNotFound)
      expect(foreign.reload).to be_pending_approval
      expect(inbox(approver)).not_to include(foreign.id)
    end
  end

  describe "other operations are unchanged" do
    it "keeps dispatch on the source's side and receipt on the destination's" do
      keeper = role_user(%i[view_stock_transfers approve_stock_transfers dispatch_stock_transfers receive_stock_transfers],
                         scope: "branch_warehouse", shift_at: shubra)
      transfer = pending(central, shubra_wh)
      expect(Inventory::StockTransferApproval.new(stock_transfer_id: transfer.id, actor: User.find(keeper.id)).call).to be_ok
      policy = StockTransferPolicy.new(User.find(keeper.id), transfer.reload)
      expect(policy.dispatch?).to be(false) # the source (Central) is not in the dispatch scope
      result = Inventory::StockTransferDispatch.new(stock_transfer_id: transfer.id, actor: User.find(keeper.id)).call
      expect(result).not_to be_ok
      expect(transfer.reload).to be_awaiting_dispatch
    end

    it "keeps rejecting, cancelling and editing a pending transfer on BOTH ends" do
      rejecter = role_user(%i[view_stock_transfers approve_stock_transfers reject_stock_transfers cancel_stock_transfers
                              edit_pending_stock_transfers], scope: "branch_warehouse", shift_at: shubra)
      transfer = pending(central, shubra_wh)
      policy = StockTransferPolicy.new(User.find(rejecter.id), transfer)
      expect(policy.approve?).to be(true)
      expect([ policy.reject?, policy.cancel?, policy.edit_pending? ]).to all(be(false))
    end

    it "leaves the owner approving any transfer of their business" do
      transfer = pending(shubra_wh, nasr_wh)
      approve_as(owner, transfer)
      expect(transfer.reload).to be_awaiting_dispatch
    end
  end
end
