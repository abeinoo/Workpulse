require "rails_helper"

# Per-warehouse "Exclude this product from low-stock alerts" (2026-12-02): the
# checkbox on every settings surface of a product/warehouse pair (warehouse
# Products tab Edit and Add, the product's availability page card and the
# product Edit page's one Save), and what the low-stock pages then show.
RSpec.describe "Low-stock alert exclusion (UI)", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:central) { business.warehouses.create!(name: "Main Warehouse", kind: "central") }
  let!(:product) { business.products.create!(name: "Gloves", sku: "GLV-1", initial_cost_price: 10, average_cost_price: 10) }
  let(:manager)  { Inventory::ProductAvailabilityManager.new(actor: owner) }

  def doc = Nokogiri::HTML(response.body)
  def row = ProductWarehouseSetting.find_by!(product: product, warehouse: central)

  def add!(**settings)
    expect(manager.add_many(warehouse_id: central.id, items: [ { product_id: product.id, **settings } ])).to be_ok
    row
  end

  before { sign_in owner }

  describe "the warehouse Products tab — Edit" do
    it "shows the checkbox (unticked by default) and saves it, audited" do
      add!(low_stock_level: 5, reorder_quantity: 0)

      get edit_inventory_warehouse_product_availability_path(central, row)
      box = doc.at_css("[data-testid='exclude-low-stock-alerts']")
      expect(box).to be_present
      expect(box["checked"]).to be_nil
      expect(response.body).to include(I18n.t("product_availability.alert_exclusion.label"))

      patch inventory_warehouse_product_availability_path(central, row), params: { product_warehouse_setting: {
        low_stock_level: "5", reorder_quantity: "0", receive_low_stock_notification: "1", exclude_from_low_stock_alerts: "1"
      } }

      expect(response).to redirect_to(inventory_warehouse_product_availabilities_path(central))
      expect(row.reload.exclude_from_low_stock_alerts).to be(true)
      expect(row.low_stock_level).to eq(5) # the threshold is kept as it is
      expect(AuditLog.where(action: "availability_update").sole.changes_json)
        .to eq("exclude_from_low_stock_alerts" => [ false, true ])
    end

    it "is labelled 'استبعاد المنتج من تنبيهات انخفاض المخزون' in Arabic" do
      add!(low_stock_level: 5, reorder_quantity: 0)
      owner.update!(preferred_locale: "ar")
      get edit_inventory_warehouse_product_availability_path(central, row)
      expect(doc.at_css("label[for='product_warehouse_setting_exclude_from_low_stock_alerts']").text.strip)
        .to eq("استبعاد المنتج من تنبيهات انخفاض المخزون")
      expect(response.body).not_to include("translation missing", "Translation missing")
    end

    it "the list marks an excluded pair and no longer shows it as low on stock" do
      add!(low_stock_level: 0, reorder_quantity: 0) # stock 0, threshold 0: low

      get inventory_warehouse_product_availabilities_path(central)
      expect(response.body).to include(I18n.t("product_availability.low_stock"))
      expect(doc.at_css("[data-testid='low-stock-alerts-excluded']")).to be_nil

      row.update!(exclude_from_low_stock_alerts: true)
      get inventory_warehouse_product_availabilities_path(central)
      expect(doc.at_css("[data-testid='low-stock-alerts-excluded']").text).to eq(I18n.t("product_availability.alert_exclusion.badge"))
      expect(doc.css(".badge-warning").map(&:text)).not_to include(I18n.t("product_availability.low_stock"))
    end
  end

  describe "the warehouse Products tab — Add products" do
    it "adds a product excluded from low-stock alerts when its box is ticked; unticked stays included" do
      mask = business.products.create!(name: "Mask", sku: "MK-1", initial_cost_price: 1, average_cost_price: 1)

      get new_inventory_warehouse_product_availability_path(central)
      expect(doc.at_css("#items_#{product.id}_exclude_from_low_stock_alerts")).to be_present

      post inventory_warehouse_product_availabilities_path(central), params: { items: {
        product.id.to_s => { selected: "1", low_stock_level: "0", reorder_quantity: "0", exclude_from_low_stock_alerts: "1" },
        mask.id.to_s    => { selected: "1", low_stock_level: "0", reorder_quantity: "0", exclude_from_low_stock_alerts: "0" }
      } }

      expect(response).to redirect_to(inventory_warehouse_product_availabilities_path(central))
      expect(ProductWarehouseSetting.where(warehouse: central).order(:product_id).pluck(:product_id, :exclude_from_low_stock_alerts))
        .to eq([ [ product.id, true ], [ mask.id, false ] ])
    end
  end

  describe "the product's availability card" do
    it "has the checkbox in the card's own Save form and saves it alone" do
      add!(low_stock_level: 3, reorder_quantity: 0)

      get availability_inventory_product_path(product)
      box = doc.at_css("[data-testid='exclude-low-stock-alerts-#{central.id}']")
      expect(box["form"]).to eq("availability-settings-#{central.id}")
      expect(box["name"]).to eq("product_warehouse_setting[exclude_from_low_stock_alerts]")

      patch availability_settings_inventory_product_path(product), params: {
        warehouse_id: central.id, return_to: "product_availability",
        product_warehouse_setting: { low_stock_level: "3", reorder_quantity: "0", exclude_from_low_stock_alerts: "1" }
      }

      expect(response).to redirect_to(availability_inventory_product_path(product))
      expect(row.reload.exclude_from_low_stock_alerts).to be(true)
      follow_redirect!
      expect(doc.at_css("[data-testid='low-stock-alerts-excluded-#{central.id}']")).to be_present
      expect(doc.at_css("[data-testid='exclude-low-stock-alerts-#{central.id}']")["checked"]).to eq("checked")
    end

    it "is saved by the product Edit page's one Save, and a card that does not send it keeps the stored value" do
      add!(low_stock_level: 3, reorder_quantity: 0)

      get edit_inventory_product_path(product)
      expect(doc.at_css("[data-testid='exclude-low-stock-alerts-#{central.id}']")["form"]).to eq("product-form")

      patch inventory_product_path(product), params: {
        product: { name: product.name, sku: product.sku },
        availability: { central.id.to_s => { low_stock_level: "3", reorder_quantity: "0", exclude_from_low_stock_alerts: "1", excluded: "0" } }
      }
      expect(row.reload.exclude_from_low_stock_alerts).to be(true)

      patch inventory_product_path(product), params: {
        product: { name: product.name, sku: product.sku },
        availability: { central.id.to_s => { low_stock_level: "4", reorder_quantity: "0", excluded: "0" } }
      }
      expect(row.reload.attributes.slice("low_stock_level", "exclude_from_low_stock_alerts"))
        .to eq("low_stock_level" => 4, "exclude_from_low_stock_alerts" => true)
    end
  end

  describe "the low-stock pages" do
    it "the Low Stock report lists a threshold-0 product at 0 stock, and drops it once excluded" do
      add!(low_stock_level: 0, reorder_quantity: 0)

      get inventory_low_stock_report_path
      expect(response.body).to include("Gloves")

      row.update!(exclude_from_low_stock_alerts: true)
      get inventory_low_stock_report_path
      expect(response.body).not_to include("Gloves")
    end
  end
end
