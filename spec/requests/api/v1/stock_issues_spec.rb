require "rails_helper"

# /api/v1/inventory/stock_issues (read).
RSpec.describe "API v1 — stock issues (read)", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }

  def sales_warehouse(name)
    business.warehouses.create!(name: name, kind: "branch",
                                branch: create(:branch, business: business, name: "#{name} branch", branch_type: "sales"))
  end

  let!(:wh_a) { sales_warehouse("Branch A") }
  let!(:wh_b) { sales_warehouse("Branch B") }
  let!(:soap) { business.products.create!(name: "Soap", sku: "SOAP-1", initial_cost_price: 4, average_cost_price: 4) }

  def receive(quantity, warehouse)
    receipt = business.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
    receipt.items.build(product: soap, quantity: quantity, unit_cost: 4)
    Inventory::GoodsReceiptPoster.new(receipt).call
  end

  def draft_issue(warehouse, quantity: 2, issued_on: Date.current)
    issue = business.stock_issues.build(warehouse: warehouse, branch: warehouse.branch, issued_on: issued_on, created_by: owner)
    issue.items.build(product: soap, quantity: quantity)
    issue.save!
    issue
  end

  def posted_issue(warehouse, quantity: 3)
    issue = business.stock_issues.build(warehouse: warehouse, branch: warehouse.branch, issued_on: Date.current, created_by: owner)
    issue.items.build(product: soap, quantity: quantity)
    approve_and_post_stock_issue(issue).issue
  end

  before do
    receive(10, wh_a)
    receive(10, wh_b)
  end

  let(:viewer_a) { user_with_stock_permissions(business, :view_stock_issues).tap { assign_warehouse!(_1, wh_a) } }

  it "refuses a user without an issue permission (403)" do
    sign_in create(:user, business: business)
    get "/api/v1/inventory/stock_issues"
    expect_standard_error(:forbidden, code: "forbidden")
  end

  it "lists only issues of the viewer's warehouses, with status and value" do
    in_a = posted_issue(wh_a)
    posted_issue(wh_b)
    sign_in viewer_a
    get "/api/v1/inventory/stock_issues", params: { page: 1, per_page: 10 }
    expect_standard_success
    expect(api_data.map { _1["id"] }).to eq([ in_a.id ])
    expect(api_data.first).to include("status" => "issued", "voided" => false, "total_value" => "12.0",
                                      "warehouse" => { "id" => wh_a.id, "name" => "Branch A" })
  end

  it "filters by workflow status" do
    draft = draft_issue(wh_a)
    posted_issue(wh_a)
    sign_in owner
    get "/api/v1/inventory/stock_issues", params: { workflow_status: "draft" }
    expect(api_data.map { _1["id"] }).to eq([ draft.id ])
  end

  it "refuses an unknown workflow status" do
    sign_in owner
    get "/api/v1/inventory/stock_issues", params: { workflow_status: "maybe" }
    expect_standard_error(:bad_request, code: "bad_request")
  end

  it "shows an issued issue with its posted line costs and no availability block" do
    issue = posted_issue(wh_a)
    sign_in viewer_a
    get "/api/v1/inventory/stock_issues/#{issue.id}"
    expect_standard_success
    expect(api_data["items"].sole).to include("quantity" => "3.0", "unit_cost" => "4.0", "total_cost" => "12.0")
    expect(api_data["availability"]).to be_nil
  end

  it "shows availability while a draft can still be approved" do
    issue = draft_issue(wh_a, quantity: 12)
    sign_in viewer_a
    get "/api/v1/inventory/stock_issues/#{issue.id}"
    expect(api_data["availability"].sole).to include("requested" => "12.0", "on_hand" => "10.0", "shortfall" => true)
  end

  it "is a 404 for an issue outside the viewer's warehouses" do
    issue = posted_issue(wh_b)
    sign_in viewer_a
    get "/api/v1/inventory/stock_issues/#{issue.id}"
    expect_standard_error(:not_found, code: "not_found")
  end

  it "is a 404 for another business's issue, even for the owner" do
    other = create(:business)
    other_wh = other.warehouses.create!(name: "Main", kind: "central")
    foreign = other.stock_issues.create!(warehouse: other_wh, issued_on: Date.current, status: :draft)
    sign_in owner
    get "/api/v1/inventory/stock_issues/#{foreign.id}"
    expect_standard_error(:not_found, code: "not_found")
  end
end
