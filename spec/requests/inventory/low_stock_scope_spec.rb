require "rails_helper"

# I4 (owner decision 2026-11-28): the two operational low-stock surfaces keep
# their own permission — and that permission's OWN warehouse scope — and never
# need view_inventory_reports:
#   * the home dashboard's Low Stock widget: View Products (PRODUCT_STOCK);
#   * the Purchase Request form's Low Stock rows: create_purchase_requests.
# No other warehouse's data appears, and no parameter widens either.
RSpec.describe "Low stock surfaces — data scope (I4)", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:alpha)   { business.warehouses.create!(name: "Alpha WH") }
  let!(:beta)    { business.warehouses.create!(name: "Beta WH") }
  let!(:foreign_wh) { other.warehouses.create!(name: "Foreign WH") }

  def low_product(owning, warehouse, name)
    owning.products.create!(name: name, sku: "#{name.parameterize}-#{SecureRandom.hex(2)}", initial_cost_price: 5, average_cost_price: 5).tap do |product|
      ProductWarehouseSetting.create!(product: product, warehouse: warehouse, low_stock_level: 10, reorder_quantity: 20)
      receipt = owning.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
      receipt.items.build(product: product, quantity: 2, unit_cost: 5) # below the level of 10
      expect(Inventory::GoodsReceiptPoster.new(receipt).call).to be_ok
    end
  end

  let!(:alpha_low)   { low_product(business, alpha, "Alpha Gel") }
  let!(:beta_low)    { low_product(business, beta, "Beta Wax") }
  let!(:foreign_low) { low_product(other, foreign_wh, "Foreign Foam") }

  # The inventory View permissions reach Alpha; create_purchase_requests reaches Beta.
  let(:split_user) do
    user_with_stock_permissions(business, *inventory_viewer_permissions, :create_purchase_requests).tap do |user|
      select_warehouses!(user.permission_role, [ alpha ], permissions: %w[view_products view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation])
      select_warehouses!(user.permission_role, [ beta ], permissions: %w[create_purchase_requests])
    end
  end

  def widget = Nokogiri::HTML(response.body).css(".dashboard-section__banner").find { _1.text.include?(I18n.t("dashboard.inventory.low_stock_title")) }&.parent
  def picker = Nokogiri::HTML(response.body).at_css("[data-purchase-request-form-target='lowStockModal']")

  describe "the home dashboard widget (View Products)" do
    it "lists only View Products' warehouses, without view_inventory_reports, and offers no Overview link" do
      expect(split_user.can?(:view_inventory_reports)).to be(false)
      sign_in split_user
      get root_path

      expect(widget.text).to include("Alpha Gel", "Alpha WH")
      expect(widget.text).not_to include("Beta Wax", "Beta WH", "Foreign Foam")
      expect(widget.to_html).not_to include(%(href="#{inventory_root_path}"))
    end

    it "ignores forged parameters" do
      sign_in split_user
      get root_path(warehouse_id: beta.id, warehouse_ids: [ beta.id, foreign_wh.id ], scope: "all")
      expect(widget.text).not_to include("Beta Wax", "Foreign Foam")
    end

    it "is absent without View Products, even with create_purchase_requests" do
      sign_in user_with_stock_permissions(business, :view_stock_issues)
      get root_path
      expect(widget).to be_nil
    end

    it "follows a scope change on the next request" do
      sign_in split_user
      select_warehouses!(split_user.permission_role, [ beta ], permissions: %w[view_products view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation])
      get root_path
      expect(widget.text).to include("Beta Wax")
      expect(widget.text).not_to include("Alpha Gel")
    end
  end

  describe "the Purchase Request form's Low Stock rows (create_purchase_requests)" do
    it "lists only create_purchase_requests' warehouses — not View Products' — without view_inventory_reports" do
      sign_in split_user
      get new_inventory_purchase_request_path

      expect(response).to have_http_status(:ok)
      expect(picker.text).to include("Beta Wax")
      expect(picker.text).not_to include("Alpha Gel", "Foreign Foam")
      expect(picker.css("[data-warehouse-id]").map { _1["data-warehouse-id"] }.uniq - [ beta.id.to_s, "" ]).to be_empty
    end

    it "ignores forged parameters" do
      sign_in split_user
      get new_inventory_purchase_request_path(warehouse_id: alpha.id, low_stock_warehouse_ids: [ alpha.id, foreign_wh.id ])
      expect(picker.text).not_to include("Alpha Gel", "Foreign Foam")
    end

    it "refuses creating a request from a Low Stock line of a warehouse outside create_purchase_requests' scope" do
      sign_in split_user
      expect do
        post inventory_purchase_requests_path, params: {
          idempotency_key: SecureRandom.uuid,
          items: [ { product_id: alpha_low.id, quantity: 1, unit_price: 1, warehouse_id: alpha.id } ]
        }
      end.not_to change(PurchaseRequest, :count)
    end
  end
end
