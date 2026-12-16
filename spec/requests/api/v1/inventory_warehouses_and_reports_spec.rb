require "rails_helper"

# /api/v1/inventory/warehouses and /api/v1/inventory/reports/current_stock (read).
RSpec.describe "API v1 — inventory warehouses and current stock", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }

  def sales_warehouse(name)
    business.warehouses.create!(name: name, kind: "branch",
                                branch: create(:branch, business: business, name: "#{name} branch", branch_type: "sales"))
  end

  let!(:wh_a)  { sales_warehouse("Branch A") }
  let!(:wh_b)  { sales_warehouse("Branch B") }
  let!(:soap)  { business.products.create!(name: "Soap", sku: "SOAP-1", initial_cost_price: 2, average_cost_price: 2) }
  let!(:towel) { business.products.create!(name: "Towel", sku: "TWL-1", initial_cost_price: 5, average_cost_price: 5) }

  def stock!(product, warehouse, quantity)
    InventoryMovement.create!(business: business, product: product, warehouse: warehouse, reason: "opening_balance",
                              direction: "in", quantity: quantity, unit_cost: product.average_cost_price, occurred_on: Date.current)
  end

  before do
    stock!(soap, wh_a, 10)
    stock!(soap, wh_b, 7)
  end

  describe "warehouses" do
    it "lists only the warehouses in the viewer's view_warehouses scope" do
      viewer = user_with_stock_permissions(business, :view_warehouses).tap { assign_warehouse!(_1, wh_a) }
      sign_in viewer
      get "/api/v1/inventory/warehouses"
      expect_standard_success
      expect(api_data.map { _1["name"] }).to eq([ "Branch A" ])
      expect(api_data.first).to include("kind" => "branch", "status" => "active")
    end

    it "is a 404 for a warehouse outside the scope" do
      viewer = user_with_stock_permissions(business, :view_warehouses).tap { assign_warehouse!(_1, wh_a) }
      sign_in viewer
      get "/api/v1/inventory/warehouses/#{wh_b.id}"
      expect_standard_error(:not_found, code: "not_found")
    end

    it "refuses a user without a warehouse permission (403)" do
      sign_in create(:user, business: business)
      get "/api/v1/inventory/warehouses"
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "shows the owner any warehouse of the business, never another business's" do
      foreign = create(:business).warehouses.create!(name: "Foreign", kind: "central")
      sign_in owner
      get "/api/v1/inventory/warehouses/#{foreign.id}"
      expect_standard_error(:not_found, code: "not_found")
    end
  end

  describe "current stock report" do
    let(:reporter_a) { user_with_stock_permissions(business, :view_inventory_reports).tap { assign_warehouse!(_1, wh_a) } }

    it "reports stock within the reports permission's own warehouses" do
      sign_in reporter_a
      get "/api/v1/inventory/reports/current_stock"
      expect_standard_success
      rows = api_data.index_by { _1.dig("product", "sku") }
      expect(rows["SOAP-1"]).to include("on_hand" => "10.0", "stock_value" => "20.0")
      expect(rows["TWL-1"]).to include("on_hand" => "0.0")
      expect(response.parsed_body["meta"]).to include("total_value" => "20.0", "out_of_stock_count" => 1)
    end

    it "gives zero stock for a warehouse outside the scope" do
      sign_in reporter_a
      get "/api/v1/inventory/reports/current_stock", params: { warehouse_id: wh_b.id }
      expect(api_data.find { _1.dig("product", "sku") == "SOAP-1" }["on_hand"]).to eq("0.0")
    end

    it "filters by stock status" do
      sign_in owner
      get "/api/v1/inventory/reports/current_stock", params: { stock_status: "out_of_stock" }
      expect(api_data.map { _1.dig("product", "sku") }).to eq([ "TWL-1" ])
    end

    it "refuses an unknown stock status (400)" do
      sign_in owner
      get "/api/v1/inventory/reports/current_stock", params: { stock_status: "maybe" }
      expect_standard_error(:bad_request, code: "bad_request")
    end

    it "refuses a user without view_inventory_reports (403)" do
      sign_in user_with_stock_permissions(business, :view_products)
      get "/api/v1/inventory/reports/current_stock"
      expect_standard_error(:forbidden, code: "forbidden")
    end
  end
end
