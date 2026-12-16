require "rails_helper"

# POST/PATCH /api/v1/inventory/goods_receipts — drafts through
# Inventory::GoodsReceiptDraftService, and INV-GR-1: a linked purchase request
# must be one the caller may receive against (web form and API alike).
RSpec.describe "Goods receipt drafts (API + web)", type: :request do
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

  let(:creator) do
    user_with_stock_permissions(business, :view_goods_receipts, :create_goods_receipts).tap { assign_warehouse!(_1, wh_a) }
  end

  def request_for(warehouse, status: "approved")
    business.purchase_requests.create!(warehouse: warehouse, status: status, created_by: owner,
                                       items_attributes: [ { product_id: soap.id, quantity: 5, unit_price: 2,
                                                             supplier_id: supplier.id, source_warehouse_id: warehouse.id } ])
  end

  # With a request, each line points at the request line it receives (model rule).
  def payload(warehouse: wh_a, request: nil)
    line = { product_id: soap.id, quantity: "3", unit_cost: "2.5" }
    line[:purchase_request_item_id] = request.items.first.id if request
    receipt = { warehouse_id: warehouse.id, supplier_id: supplier.id, received_on: Date.current.iso8601,
                funding_source_kind: "supplier_credit", items_attributes: [ line ] }
    receipt[:purchase_request_id] = request.id if request
    { goods_receipt: receipt }
  end

  describe "API" do
    it "creates an audited draft in a warehouse of the create scope" do
      sign_in creator
      post "/api/v1/inventory/goods_receipts", params: payload, as: :json
      expect_standard_success(:created)
      expect(api_data).to include("approval_status" => "draft", "total_value" => "7.5",
                                  "created_by" => { "id" => creator.id, "full_name" => creator.full_name })
      expect(AuditLog.where(auditable_type: "GoodsReceipt", auditable_id: api_data["id"], action: "create")).to exist
    end

    it "refuses a warehouse outside the create scope (403, nothing saved)" do
      sign_in creator
      expect { post "/api/v1/inventory/goods_receipts", params: payload(warehouse: wh_b), as: :json }
        .not_to change(GoodsReceipt, :count)
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "reports a missing warehouse as a validation error (422)" do
      sign_in creator
      post "/api/v1/inventory/goods_receipts", params: { goods_receipt: { received_on: Date.current.iso8601 } }, as: :json
      expect_standard_error(:unprocessable_content, code: "validation_failed")
    end

    it "edits a draft and records the update" do
      sign_in creator
      post "/api/v1/inventory/goods_receipts", params: payload, as: :json
      id = api_data["id"]
      patch "/api/v1/inventory/goods_receipts/#{id}", params: { goods_receipt: { notes: "Checked" } }, as: :json
      expect_standard_success
      expect(api_data["notes"]).to eq("Checked")
      expect(AuditLog.where(auditable_type: "GoodsReceipt", auditable_id: id, action: "update")).to exist
    end

    it "links a purchase request the caller may receive against" do
      request = request_for(wh_a)
      sign_in creator
      post "/api/v1/inventory/goods_receipts", params: payload(request: request), as: :json
      expect_standard_success(:created)
      expect(api_data["purchase_request_id"]).to eq(request.id)
    end

    it "refuses a purchase request outside the receive scope (INV-GR-1)" do
      request = request_for(wh_b)
      sign_in creator
      expect { post "/api/v1/inventory/goods_receipts", params: payload(request: request), as: :json }
        .not_to change(GoodsReceipt, :count)
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "refuses a request that is not receivable (not approved)" do
      request = request_for(wh_a, status: "draft")
      sign_in creator
      post "/api/v1/inventory/goods_receipts", params: payload(request: request), as: :json
      expect_standard_error(:forbidden, code: "forbidden")
    end
  end

  describe "web form (INV-GR-1)" do
    it "refuses a crafted purchase request outside the receive scope" do
      request = request_for(wh_b)
      sign_in creator
      expect { post inventory_goods_receipts_path, params: payload(request: request) }
        .not_to change(GoodsReceipt, :count)
      expect(response).to redirect_to(root_path)
    end

    it "refuses moving a draft to such a request on edit" do
      receipt = business.goods_receipts.create!(warehouse: wh_a, supplier: supplier, received_on: Date.current, created_by: creator,
                                                items_attributes: [ { product_id: soap.id, quantity: 1, unit_cost: 1 } ])
      request = request_for(wh_b)
      sign_in creator
      patch inventory_goods_receipt_path(receipt), params: { goods_receipt: { purchase_request_id: request.id } }
      expect(response).to redirect_to(root_path)
      expect(receipt.reload.purchase_request_id).to be_nil
    end

    it "still creates a receipt from a request in scope" do
      request = request_for(wh_a)
      sign_in creator
      expect { post inventory_goods_receipts_path, params: payload(request: request) }
        .to change(GoodsReceipt, :count).by(1)
    end
  end
end
