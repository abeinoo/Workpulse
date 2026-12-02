require "rails_helper"

# Report branch filters after the retirement of warehouse ↔ branch supply
# links: a branch's Low Stock = its OWN warehouse ∩ the viewer's warehouses;
# Consumption names the warehouse stock actually left from; a forged branch id
# never shows data outside the viewer's warehouses.
RSpec.describe "Inventory reports — branch filters without supply links", type: :request do
  let(:business) { create(:business) }
  let(:owner)    { create(:user, :super_admin, business: business) }
  let!(:nasr)    { business.branches.create!(name: "Nasr", active: true) }
  let!(:maadi)   { business.branches.create!(name: "Maadi", active: true) }
  let!(:central) { business.warehouses.create!(name: "Central", kind: "central") }
  let!(:nasr_wh) { business.warehouses.create!(name: "Nasr store", kind: "branch", branch: nasr) }
  let!(:maadi_wh) { business.warehouses.create!(name: "Maadi store", kind: "branch", branch: maadi) }
  let!(:product) { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10) }

  before do
    [ central, nasr_wh, maadi_wh ].each do |wh|
      ProductWarehouseSetting.create!(product: product, warehouse: wh, low_stock_level: 5, reorder_quantity: 10)
      InventoryMovement.create!(business: business, product: product, warehouse: wh, direction: "in", reason: "opening_balance",
                                quantity: 2, unit_cost: 10, occurred_on: Date.current - 5)
    end
    # A central issue whose beneficiary is Maadi.
    InventoryMovement.create!(business: business, product: product, warehouse: central, branch: maadi, direction: "out",
                              reason: "stock_issue", quantity: 1, unit_cost: 10, occurred_on: Date.current)
  end

  def scoped_viewer(*warehouses)
    user = create(:user, business: business)
    role = inventory_role!(business, permissions: %w[view_inventory_reports view_products view_warehouses], warehouses: warehouses)
    user.update_column(:permission_role_id, role.id)
    user
  end

  def low_stock_warehouses = Nokogiri::HTML(response.body).css("table tbody tr").map(&:text).join(" ")

  describe "Low Stock" do
    it "narrows a branch to its own warehouse — not the central warehouse its issues came from" do
      sign_in owner
      get inventory_low_stock_report_path, params: { branch_id: maadi.id }

      expect(low_stock_warehouses).to include("Maadi store")
      expect(low_stock_warehouses).not_to include("Central", "Nasr store")
    end

    it "ignores a branch outside a scoped viewer's list — they still see only their own warehouse, never more" do
      sign_in scoped_viewer(nasr_wh)
      get inventory_low_stock_report_path, params: { branch_id: maadi.id }

      expect(low_stock_warehouses).to include("Nasr store")
      expect(low_stock_warehouses).not_to include("Maadi store", "Central")
    end
  end

  describe "Consumption" do
    it "names the warehouse the consumption left from" do
      sign_in owner
      get inventory_consumption_report_path, params: { period: "month" }

      row = Nokogiri::HTML(response.body).css("table tbody tr").find { |tr| tr.text.include?("Maadi") }
      expect(row.text).to include("Central")
      expect(response.body).to include(I18n.t("inventory.reports.fields.issued_from"))
    end

    it "offers a scoped viewer only the branches of their warehouses, and ignores a forged branch id" do
      sign_in scoped_viewer(nasr_wh)
      get inventory_consumption_report_path, params: { period: "month", branch_id: maadi.id }

      body = Nokogiri::HTML(response.body)
      expect(body.css("select[name='branch_id'] option").map(&:text)).not_to include("Maadi")
      expect(body.css("table tbody").text).not_to include("Maadi", "Central")
    end
  end

  describe "Stock Movements" do
    it "returns nothing outside the viewer's warehouses for a forged branch id" do
      sign_in scoped_viewer(nasr_wh)
      get inventory_movements_report_path, params: { branch_id: maadi.id }

      expect(Nokogiri::HTML(response.body).css("table tbody").text).not_to include("Central", "Maadi store")
    end
  end
end
