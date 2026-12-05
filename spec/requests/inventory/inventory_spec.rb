require "rails_helper"

RSpec.describe "Inventory", type: :request do
  let(:business) { create(:business) }
  let(:owner)    { create(:user, :super_admin, business: business) }

  let(:manager) do
    role = inventory_role!(business, name: "Inv Manager",
                                             permissions: %w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation manage_inventory])
    create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
  end

  let(:accountant) do
    role = inventory_role!(business, name: "Inv Accountant",
                                             permissions: %w[view_inventory_reports])
    create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
  end

  let(:employee) { create(:user, business: business) }

  describe "access control" do
    it "denies a plain employee" do
      sign_in employee
      get inventory_root_path
      expect(response).to redirect_to(root_path)
    end

    it "refuses the Overview to an inventory manager without view_inventory_reports (2026-11-28)" do
      sign_in manager
      get inventory_root_path
      expect(response).to redirect_to(root_path)
    end

    it "allows the Overview with view_inventory_reports" do
      sign_in user_with_stock_permissions(business, *inventory_viewer_permissions, :view_inventory_reports)
      get inventory_root_path
      expect(response).to have_http_status(:ok)
    end
  end

  describe "index pages render" do
    before { sign_in owner }

    %i[
      inventory_root_path inventory_warehouses_path inventory_suppliers_path
      inventory_brands_path inventory_product_categories_path inventory_products_path
      inventory_goods_receipts_path inventory_stock_issues_path
    ].each do |path_helper|
      it "GET #{path_helper} returns 200" do
        get public_send(path_helper)
        expect(response).to have_http_status(:ok)
      end
    end

    it "renders the new-product and new-receipt forms" do
      get new_inventory_product_path
      expect(response).to have_http_status(:ok)
      get new_inventory_goods_receipt_path
      expect(response).to have_http_status(:ok)
      get new_inventory_stock_issue_path
      expect(response).to have_http_status(:ok)
    end
  end

  describe "creating records end-to-end" do
    before { sign_in owner }

    # Warehouses are created only from a Location's page (2026-12-03).
    def create_warehouse_from_location(name)
      hq = business.branches.create!(name: "HQ #{name}", active: true)
      patch admin_branch_path(hq), params: { branch: { name: hq.name, associated_warehouse_id: OrganizationAccess::LocationWarehouse::NEW_OPTION,
                                                       new_warehouse_name: name } }
      expect(response).to redirect_to(admin_branch_path(hq))
    end

    it "creates a warehouse, product, posts a receipt, then a stock issue from the selected warehouse" do
      create_warehouse_from_location("Main")
      central = business.warehouses.find_by!(name: "Main")
      branch = business.branches.create!(name: "Main Branch", active: true)
      warehouse = branch_warehouse_for(branch)

      post inventory_products_path, params: {
        product: { name: "Shampoo", sku: "SH-1", initial_cost_price: 10, low_stock_level: 2 }
      }
      product = business.products.find_by!(sku: "SH-1")

      post inventory_goods_receipts_path, params: {
        goods_receipt: {
          warehouse_id: warehouse.id, received_on: Date.current,
          items_attributes: { "0" => { product_id: product.id, quantity: 10, unit_cost: 12 } }
        }
      }
      expect(business.goods_receipts.count).to eq(1)
      receipt = business.goods_receipts.last
      expect(receipt).to be_draft
      expect(product.reload.current_stock).to eq(0) # draft receipts never touch stock

      post submit_inventory_goods_receipt_path(receipt)
      expect(receipt.reload).to be_approval_pending_approval

      post approve_inventory_goods_receipt_path(receipt)
      expect(receipt.reload).to be_approval_approved

      post confirm_inventory_goods_receipt_path(receipt)
      expect(receipt.reload).to be_confirmed
      expect(product.reload.current_stock).to eq(10)
      expect(product.average_cost_price).to eq(12)

      post inventory_stock_issues_path, params: {
        stock_issue: {
          warehouse_id: warehouse.id, issued_on: Date.current,
          items_attributes: { "0" => { product_id: product.id, quantity: 3 } }
        }
      }
      expect(business.stock_issues.count).to eq(1)
      issue = business.stock_issues.last
      expect(issue).to be_draft
      expect(product.reload.current_stock).to eq(10) # draft issues never touch stock

      post submit_inventory_stock_issue_path(issue)
      expect(issue.reload).to be_pending_approval

      post approve_inventory_stock_issue_path(issue)
      expect(issue.reload).to be_approved
      expect(product.reload.current_stock).to eq(10) # approval alone never deducts stock

      post confirm_inventory_stock_issue_path(issue)
      expect(issue.reload).to be_issued
      expect(issue.warehouse).to eq(warehouse)
      expect(product.reload.current_stock).to eq(7)
      expect(InventoryMovement.where(warehouse: central)).to be_empty
    end

    it "creates the stock issue draft regardless of on-hand stock, but refuses to approve (reserve) an over-issue" do
      create_warehouse_from_location("Main")
      warehouse = business.warehouses.find_by!(name: "Main")
      post inventory_products_path, params: { product: { name: "Mask", sku: "MK-1", initial_cost_price: 5 } }
      product = business.products.find_by!(sku: "MK-1")
      branch = business.branches.create!(name: "Main Branch", active: true)
      branch_warehouse_for(branch)

      post inventory_stock_issues_path, params: {
        stock_issue: {
          warehouse_id: warehouse.id, branch_id: branch.id, issued_on: Date.current, beneficiary: branch.id.to_s,
          items_attributes: { "0" => { product_id: product.id, quantity: 5 } }
        }
      }
      expect(business.stock_issues.count).to eq(1)
      issue = business.stock_issues.last

      post submit_inventory_stock_issue_path(issue)
      post approve_inventory_stock_issue_path(issue)

      expect(flash[:alert]).to include("Not enough stock for Mask")
      expect(issue.reload).to be_pending_approval # approval refused — nothing reserved, never issued
      expect(product.reload.current_stock).to eq(0)
      expect(issue.inventory_movements.count).to eq(0)
    end
  end

  describe "accountant (reports-only) access" do
    before { sign_in accountant }

    it "can reach the inventory dashboard" do
      get inventory_root_path
      expect(response).to have_http_status(:ok)
    end

    it "cannot create a warehouse (there is no independent creation for anyone)" do
      post "/inventory/warehouses", params: { warehouse: { name: "X", status: "active" } }
      expect(response).to have_http_status(:not_found)
      expect(business.warehouses.count).to eq(0)
    end
  end
end
