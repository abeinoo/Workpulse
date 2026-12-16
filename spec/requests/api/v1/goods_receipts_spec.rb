require "rails_helper"

# /api/v1/inventory/goods_receipts (read).
RSpec.describe "API v1 — goods receipts (read)", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }

  def sales_warehouse(name)
    business.warehouses.create!(name: name, kind: "branch",
                                branch: create(:branch, business: business, name: "#{name} branch", branch_type: "sales"))
  end

  let!(:wh_a)     { sales_warehouse("Branch A") }
  let!(:wh_b)     { sales_warehouse("Branch B") }
  let!(:supplier) { business.suppliers.create!(name: "Acme") }
  let!(:soap)     { business.products.create!(name: "Soap", sku: "SOAP-1", initial_cost_price: 2, average_cost_price: 2) }

  def receipt!(warehouse, received_on: Date.new(2026, 5, 10), quantity: 4, unit_cost: 2.5)
    business.goods_receipts.create!(warehouse: warehouse, supplier: supplier, received_on: received_on,
                                    items_attributes: [ { product_id: soap.id, quantity: quantity, unit_cost: unit_cost } ])
  end

  let!(:in_a) { receipt!(wh_a) }
  let!(:in_b) { receipt!(wh_b, received_on: Date.new(2026, 5, 12)) }

  let(:viewer_a) { user_with_stock_permissions(business, :view_goods_receipts).tap { assign_warehouse!(_1, wh_a) } }

  it "refuses a user without a receipt permission (403)" do
    sign_in create(:user, business: business)
    get "/api/v1/inventory/goods_receipts"
    expect_standard_error(:forbidden, code: "forbidden")
  end

  it "lists only receipts of the viewer's warehouses, with amounts" do
    sign_in viewer_a
    get "/api/v1/inventory/goods_receipts", params: { page: 1, per_page: 10 }
    expect_standard_success
    expect(api_data.map { _1["id"] }).to eq([ in_a.id ])
    expect(api_data.first).to include("receipt_number" => in_a.receipt_number, "total_value" => "10.0",
                                      "settled_amount" => "0.0", "remaining_amount" => "10.0",
                                      "approval_status" => "draft", "receiving_status" => "not_received",
                                      "supplier" => { "id" => supplier.id, "name" => "Acme" })
  end

  it "filters by received date" do
    sign_in owner
    get "/api/v1/inventory/goods_receipts", params: { date_from: "2026-05-11" }
    expect(api_data.map { _1["id"] }).to eq([ in_b.id ])
  end

  it "refuses an unknown approval status" do
    sign_in owner
    get "/api/v1/inventory/goods_receipts", params: { approval_status: "maybe" }
    expect_standard_error(:bad_request, code: "bad_request")
  end

  it "refuses a malformed date" do
    sign_in owner
    get "/api/v1/inventory/goods_receipts", params: { date_to: "10/05/2026" }
    expect_standard_error(:bad_request, code: "bad_request")
  end

  it "shows a receipt in scope with its items" do
    sign_in viewer_a
    get "/api/v1/inventory/goods_receipts/#{in_a.id}"
    expect_standard_success
    expect(api_data).to include("financial_status" => "pending_settlement")
    expect(api_data["items"].sole).to include("product" => { "id" => soap.id, "name" => "Soap", "sku" => "SOAP-1" },
                                              "quantity" => "4.0", "unit_cost" => "2.5", "total_cost" => "10.0")
  end

  it "is a 404 for a receipt outside the viewer's warehouses" do
    sign_in viewer_a
    get "/api/v1/inventory/goods_receipts/#{in_b.id}"
    expect_standard_error(:not_found, code: "not_found")
  end

  it "is a 404 for another business's receipt, even for the owner" do
    other = create(:business)
    other_wh = other.warehouses.create!(name: "Main", kind: "central")
    other_product = other.products.create!(name: "X", sku: "X-1", initial_cost_price: 1, average_cost_price: 1)
    foreign = other.goods_receipts.create!(warehouse: other_wh, received_on: Date.current,
                                           items_attributes: [ { product_id: other_product.id, quantity: 1, unit_cost: 1 } ])
    sign_in owner
    get "/api/v1/inventory/goods_receipts/#{foreign.id}"
    expect_standard_error(:not_found, code: "not_found")
  end
end
