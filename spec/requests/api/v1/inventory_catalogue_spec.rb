require "rails_helper"

# /api/v1/inventory/products, /brands, /product_categories (read).
RSpec.describe "API v1 — inventory catalogue", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }

  def sales_warehouse(name)
    business.warehouses.create!(name: name, kind: "branch",
                                branch: create(:branch, business: business, name: "#{name} branch", branch_type: "sales"))
  end

  let!(:wh_a)   { sales_warehouse("Branch A") }
  let!(:wh_b)   { sales_warehouse("Branch B") }
  let!(:brand)  { business.brands.create!(name: "Acme") }
  let!(:hair)   { business.product_categories.create!(name: "Hair") }
  let!(:soap)   { business.products.create!(name: "Soap", sku: "SOAP-1", initial_cost_price: 2, average_cost_price: 2, brand: brand) }
  let!(:towel)  { business.products.create!(name: "Towel", sku: "TWL-1", initial_cost_price: 5, average_cost_price: 5, product_category: hair) }

  def stock!(product, warehouse, quantity)
    InventoryMovement.create!(business: business, product: product, warehouse: warehouse, reason: "opening_balance",
                              direction: "in", quantity: quantity, unit_cost: product.average_cost_price, occurred_on: Date.current)
  end

  before do
    stock!(soap, wh_a, 10)
    stock!(soap, wh_b, 7)
    stock!(towel, wh_b, 3)
  end

  # view_products limited to Branch A.
  let(:viewer_a) { user_with_stock_permissions(business, :view_products).tap { assign_warehouse!(_1, wh_a) } }

  describe "products" do
    it "refuses a user without a catalogue permission (403)" do
      sign_in create(:user, business: business)
      get "/api/v1/inventory/products"
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "gives on-hand stock within the viewer's warehouse reach only, without cost" do
      sign_in viewer_a
      get "/api/v1/inventory/products"
      expect_standard_success
      rows = api_data.index_by { _1["sku"] }
      expect(rows["SOAP-1"]).to include("on_hand" => "10.0", "brand" => { "id" => brand.id, "name" => "Acme" })
      expect(rows["TWL-1"]).to include("on_hand" => "0.0", "category" => { "id" => hair.id, "name" => "Hair" })
      expect(rows["SOAP-1"]).not_to have_key("average_cost_price")
    end

    it "gives the owner every warehouse's stock and narrows to one warehouse on request" do
      sign_in owner
      get "/api/v1/inventory/products"
      expect(api_data.find { _1["sku"] == "SOAP-1" }["on_hand"]).to eq("17.0")
    end

    it "narrows the owner's list to one warehouse" do
      sign_in owner
      get "/api/v1/inventory/products", params: { warehouse_id: wh_b.id }
      expect(api_data.find { _1["sku"] == "SOAP-1" }["on_hand"]).to eq("7.0")
    end

    it "refuses a warehouse outside the viewer's reach (403)" do
      sign_in viewer_a
      get "/api/v1/inventory/products", params: { warehouse_id: wh_b.id }
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "searches by name, SKU or barcode and filters by brand" do
      soap.product_barcodes.create!(barcode: "6281000011111", is_primary: true)
      sign_in owner
      get "/api/v1/inventory/products", params: { q: "628100001" }
      expect(api_data.map { _1["sku"] }).to eq([ "SOAP-1" ])
      expect(api_data.first["barcodes"]).to eq([ { "barcode" => "6281000011111", "primary" => true } ])
    end

    it "filters by brand" do
      sign_in owner
      get "/api/v1/inventory/products", params: { brand_id: brand.id }
      expect(api_data.map { _1["sku"] }).to eq([ "SOAP-1" ])
    end

    it "shows a product without valuation fields to a view_products viewer" do
      sign_in viewer_a
      get "/api/v1/inventory/products/#{soap.id}"
      expect_standard_success
      expect(api_data).to include("sku" => "SOAP-1")
      expect(api_data.keys).not_to include("average_cost_price", "stock_by_warehouse", "stock_value")
    end

    it "shows valuation within the valuation permission's own reach" do
      valuer = user_with_stock_permissions(business, :view_products, :view_stock_valuation).tap { assign_warehouse!(_1, wh_a) }
      sign_in valuer
      get "/api/v1/inventory/products/#{soap.id}"
      expect_standard_success
      expect(api_data).to include("average_cost_price" => "2.0", "on_hand" => "10.0", "stock_value" => "20.0")
      expect(api_data["stock_by_warehouse"]).to eq([ { "warehouse" => { "id" => wh_a.id, "name" => "Branch A" }, "quantity" => "10.0" } ])
    end

    it "is a 404 for another business's product" do
      foreign = create(:business).products.create!(name: "X", sku: "X-1", initial_cost_price: 1, average_cost_price: 1)
      sign_in owner
      get "/api/v1/inventory/products/#{foreign.id}"
      expect_standard_error(:not_found, code: "not_found")
    end
  end

  describe "brands and categories" do
    it "lists brands and active categories" do
      business.product_categories.create!(name: "Old", active: false)
      sign_in viewer_a
      get "/api/v1/inventory/brands"
      expect(api_data).to eq([ { "id" => brand.id, "name" => "Acme" } ])
    end

    it "lists active categories, all with include_inactive" do
      business.product_categories.create!(name: "Old", active: false)
      sign_in viewer_a
      get "/api/v1/inventory/product_categories", params: { include_inactive: "true" }
      expect(api_data.map { _1["name"] }).to eq(%w[Hair Old])
    end

    it "refuses brands without a catalogue permission" do
      sign_in create(:user, business: business)
      get "/api/v1/inventory/brands"
      expect_standard_error(:forbidden, code: "forbidden")
    end
  end
end
