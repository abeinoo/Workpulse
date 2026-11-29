require "rails_helper"

# P1 (2026-11-28): recording a settlement on a goods receipt needs an approve
# permission (approve_goods_receipts / manage_inventory) AND the receipt's
# warehouse inside THAT permission's own scope; reversing one needs a void
# permission (void_goods_receipts / manage_inventory) and ITS scope. The
# view_inventory scope that finds the receipt never authorizes either.
# Enforced by GoodsReceiptPolicy#settle? / #reverse_settlement? AND by
# GoodsReceiptSettlementRecorder / Reverser themselves (direct calls).
RSpec.describe "Goods receipt settlements — warehouse scope (P1)", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:other_owner) { create(:user, :owner, business: other) }
  let!(:a) { business.warehouses.create!(name: "WH A") }
  let!(:b) { business.warehouses.create!(name: "WH B") }
  let!(:f) { other.warehouses.create!(name: "WH F") }
  let!(:product)  { business.products.create!(name: "Gel", sku: "G-1", initial_cost_price: 10, average_cost_price: 10) }
  let!(:fproduct) { other.products.create!(name: "Far Gel", sku: "G-F", initial_cost_price: 10, average_cost_price: 10) }

  # An approved Supplier Credit receipt of 500 (nothing paid yet).
  def approved_receipt(owning = business, warehouse = a, item = product, approver = owner)
    receipt = owning.goods_receipts.build(warehouse: warehouse, received_on: Date.current, funding_source_kind: "supplier_credit",
                                          created_by: approver)
    receipt.items.build(product: item, quantity: 10, unit_cost: 50)
    receipt.save!
    receipt.update_columns(approval_status: "pending_approval")
    expect(Inventory::GoodsReceiptApproval.new(goods_receipt_id: receipt.id, actor: approver).approve!).to be_ok
    receipt.reload
  end

  def pay!(receipt, actor, amount: 100)
    Inventory::GoodsReceiptSettlementRecorder.new(receipt.id, actor: actor,
                                                  params: { source_kind: "company_cash", amount: amount.to_s, payment_date: Date.current.to_s })
                                             .call
  end

  def reverse!(receipt, settlement, actor)
    Inventory::GoodsReceiptSettlementReverser.new(goods_receipt_id: receipt.id, settlement_id: settlement.id, actor: actor,
                                                  reason: "Wrong payer").call
  end

  # The inventory View permissions reach `view`; the operation permission reaches `op`.
  def user_for(permission, view:, op:)
    user_with_stock_permissions(business, *inventory_viewer_permissions, permission).tap do |user|
      select_warehouses!(user.permission_role, view, permissions: %w[view_products view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation])
      select_warehouses!(user.permission_role, op, permissions: [ permission.to_s ])
    end
  end

  # Sign in and settle the session; every request below runs as `user`.
  def act_as(user)
    sign_out :user
    sign_in user
    get root_path
    expect(controller.current_user).to eq(user)
  end

  def remaining(receipt) = receipt.reload.remaining_settlement_amount

  def post_payment(receipt)
    post inventory_goods_receipt_settlements_path(receipt), params: {
      settlement: { source_kind: "company_cash", amount: "100", payment_date: Date.current.to_s }
    }
  end

  describe "recording a settlement (approve scope)" do
    let!(:receipt_a) { approved_receipt }

    it "succeeds when the approve permission's own scope reaches the receipt's warehouse" do
      approver = user_for(:approve_goods_receipts, view: [ a ], op: [ a ])
      act_as approver
      post_payment(receipt_a)
      expect(controller.current_user).to eq(approver)
      expect(flash[:notice]).to be_present
      expect(remaining(receipt_a)).to eq(400)
    end

    it "is refused when only the VIEW scope reaches it (the confirmed bypass: approve scope = B, receipt in A)" do
      approver = user_for(:approve_goods_receipts, view: [ a ], op: [ b ])
      expect(GoodsReceiptPolicy.new(approver, receipt_a).settle?).to be(false)

      act_as approver
      get new_inventory_goods_receipt_settlement_path(receipt_a)
      expect(controller.current_user).to eq(approver)
      expect(response).to redirect_to(root_path)

      post_payment(receipt_a)
      expect(controller.current_user).to eq(approver)
      expect(response).to redirect_to(root_path)
      expect(remaining(receipt_a)).to eq(500)
    end

    it "is refused by the service itself on a direct call — no settlement, no audit entry" do
      approver = user_for(:approve_goods_receipts, view: [ a ], op: [ b ])
      result = nil
      expect { result = pay!(receipt_a, approver) }.not_to(change { AuditLog.where(action: "record_settlement").count })
      expect(result).not_to be_ok
      expect(result.error).to eq(I18n.t("inventory.errors.warehouse_not_accessible"))
      expect(remaining(receipt_a)).to eq(500)
    end

    it "is refused by the service to a user without any approve permission, whatever their view scope" do
      viewer = user_with_stock_permissions(business, *inventory_viewer_permissions, warehouses: [ a ])
      result = pay!(receipt_a, viewer)
      expect(result).not_to be_ok
      expect(result.error).to eq(I18n.t("flash.not_authorized"))
      expect(remaining(receipt_a)).to eq(500)
    end

    it "does not take another operation's scope: a void scope on A does not allow recording" do
      voider = user_for(:void_goods_receipts, view: [ a ], op: [ a ])
      expect(GoodsReceiptPolicy.new(voider, receipt_a).settle?).to be(false)
      expect(pay!(receipt_a, voider)).not_to be_ok
    end

    it "refuses another business's receipt, by request and by service" do
      foreign = approved_receipt(other, f, fproduct, other_owner)
      approver = user_for(:approve_goods_receipts, view: [ a ], op: [ a ])
      act_as approver
      post_payment(foreign)
      expect(response).to have_http_status(:not_found)
      expect { pay!(foreign, approver) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(remaining(foreign)).to eq(500)
    end

    it "takes a scope change into account on the next request" do
      approver = user_for(:approve_goods_receipts, view: [ a ], op: [ a ])
      select_warehouses!(approver.permission_role, [ b ], permissions: %w[approve_goods_receipts])
      expect(pay!(receipt_a, User.find(approver.id))).not_to be_ok
    end

    it "keeps working for the owner and for manage_inventory in its own scope" do
      expect(pay!(receipt_a, owner)).to be_ok
      umbrella = user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_inventory, warehouses: [ a ])
      expect(pay!(receipt_a, umbrella)).to be_ok
      expect(remaining(receipt_a)).to eq(300)
    end
  end

  describe "reversing a settlement (void scope)" do
    let!(:receipt_a)  { approved_receipt }
    let!(:settlement) { pay!(receipt_a, owner).settlement }

    def patch_reverse(receipt, settlement)
      patch reverse_inventory_goods_receipt_settlement_path(receipt, settlement), params: { reversal_reason: "Wrong payer" }
    end

    it "succeeds when the void permission's own scope reaches the receipt's warehouse" do
      voider = user_for(:void_goods_receipts, view: [ a ], op: [ a ])
      act_as voider
      patch_reverse(receipt_a, settlement)
      expect(controller.current_user).to eq(voider)
      expect(remaining(receipt_a)).to eq(500)
    end

    it "is refused when only the view scope reaches it (void scope = B)" do
      voider = user_for(:void_goods_receipts, view: [ a ], op: [ b ])
      expect(GoodsReceiptPolicy.new(voider, receipt_a).reverse_settlement?).to be(false)
      act_as voider
      patch_reverse(receipt_a, settlement)
      expect(controller.current_user).to eq(voider)
      expect(response).to redirect_to(root_path)
      expect(remaining(receipt_a)).to eq(400)
    end

    it "is refused by the service itself on a direct call, and to an approve-only user" do
      out_of_scope = user_for(:void_goods_receipts, view: [ a ], op: [ b ])
      result = reverse!(receipt_a, settlement, out_of_scope)
      expect(result).not_to be_ok
      expect(result.error).to eq(I18n.t("inventory.errors.warehouse_not_accessible"))

      approver = user_for(:approve_goods_receipts, view: [ a ], op: [ a ])
      expect(GoodsReceiptPolicy.new(approver, receipt_a).reverse_settlement?).to be(false)
      expect(reverse!(receipt_a, settlement, approver).error).to eq(I18n.t("flash.not_authorized"))
      expect(remaining(receipt_a)).to eq(400)
    end

    it "refuses another business's actor" do
      expect { reverse!(receipt_a, settlement, other_owner) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(remaining(receipt_a)).to eq(400)
    end

    it "keeps working for the owner" do
      expect(reverse!(receipt_a, settlement, owner)).to be_ok
      expect(remaining(receipt_a)).to eq(500)
    end
  end
end
