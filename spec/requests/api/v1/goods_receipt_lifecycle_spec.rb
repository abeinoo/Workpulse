require "rails_helper"

# /api/v1/inventory/goods_receipts/:id/{submit,approve,reject,confirm,void,cancel}
# — the web lifecycle actions through the same lookups, policy rules and services.
RSpec.describe "API v1 — goods receipt lifecycle", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }

  def sales_warehouse(name)
    business.warehouses.create!(name: name, kind: "branch",
                                branch: create(:branch, business: business, name: "#{name} branch", branch_type: "sales"))
  end

  let!(:wh_a) { sales_warehouse("Branch A") }
  let!(:wh_b) { sales_warehouse("Branch B") }
  let!(:soap) { business.products.create!(name: "Soap", sku: "SOAP-1", initial_cost_price: 2, average_cost_price: 2) }

  def user_on_a(*permissions) = user_with_stock_permissions(business, *permissions).tap { assign_warehouse!(_1, wh_a) }

  let(:creator)   { user_on_a(:view_goods_receipts, :create_goods_receipts) }
  let(:approver)  { user_on_a(:view_goods_receipts, :approve_goods_receipts) }
  let(:confirmer) { user_on_a(:view_goods_receipts, :confirm_goods_receipts) }
  let(:voider)    { user_on_a(:view_goods_receipts, :void_goods_receipts) }

  def receipt!(warehouse: wh_a, by: creator)
    business.goods_receipts.create!(warehouse: warehouse, received_on: Date.current, created_by: by,
                                    items_attributes: [ { product_id: soap.id, quantity: 4, unit_cost: 2.5 } ])
  end

  def act(user, receipt, action, **params)
    sign_in user
    patch "/api/v1/inventory/goods_receipts/#{receipt.id}/#{action}", params: params, as: :json
  end

  it "runs submit → approve → confirm with separate users, posting the stock, then voids with a reason" do
    receipt = receipt!
    act(creator, receipt, :submit)
    expect_standard_success
    expect(api_data["approval_status"]).to eq("pending_approval")

    act(approver, receipt, :approve)
    expect_standard_success
    expect(api_data["approval_status"]).to eq("approved")

    act(confirmer, receipt, :confirm)
    expect_standard_success
    expect(api_data).to include("status" => "confirmed", "receiving_status" => "received")
    expect(Inventory::StockLevels.totals_for(business, warehouse_ids: [ wh_a.id ])[soap.id].to_d).to eq(4)

    act(voider, receipt, :void, void_reason: "Wrong supplier")
    expect_standard_success
    expect(api_data).to include("receiving_status" => "voided", "void_reason" => "Wrong supplier")
  end

  it "refuses self-approval by the requester (422, unchanged)" do
    both = user_on_a(:view_goods_receipts, :create_goods_receipts, :approve_goods_receipts)
    receipt = receipt!(by: both)
    act(both, receipt, :submit)
    act(both, receipt, :approve)
    expect_standard_error(:unprocessable_content, code: "business_rule_violation")
    expect(receipt.reload.approval_status).to eq("pending_approval")
  end

  it "requires a reason to reject (422) and records it" do
    receipt = receipt!
    act(creator, receipt, :submit)
    act(approver, receipt, :reject)
    expect_standard_error(:unprocessable_content, code: "business_rule_violation")

    act(approver, receipt, :reject, rejection_reason: "Prices wrong")
    expect_standard_success
    expect(api_data).to include("approval_status" => "rejected", "rejection_reason" => "Prices wrong")
  end

  it "lets the requester cancel a pending receipt with a reason" do
    receipt = receipt!
    act(creator, receipt, :submit)
    act(creator, receipt, :cancel, cancellation_reason: "Duplicate")
    expect_standard_success
    expect(api_data["receiving_status"]).to eq("voided")
  end

  it "refuses an action without its own permission (403)" do
    receipt = receipt!
    act(creator, receipt, :submit)
    act(creator, receipt, :approve)
    expect_standard_error(:forbidden, code: "forbidden")
  end

  it "is a 404 for a receipt outside the operation's warehouse scope" do
    receipt = receipt!(warehouse: wh_b, by: owner)
    act(creator, receipt, :submit)
    expect_standard_error(:not_found, code: "not_found")
  end
end
