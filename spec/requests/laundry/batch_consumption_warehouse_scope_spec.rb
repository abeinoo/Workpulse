require "rails_helper"

# Laundry batch material consumption (Locations redesign, 2026-12-03): it
# posts an OUT inventory movement ONLY from the warehouse ASSOCIATED with the
# batch's Laundry location (Warehouse#associated_branch_id) — never a central
# fallback, never another location's, never chosen by name or from the request.
# No association: blocked with an instruction. Stock held elsewhere reaches it
# by a Stock Transfer first. Association grants no access: the user
# must still reach it for record_batch_consumption (User#inventory_warehouse_ids),
# checked in Laundry::LaundryBatchService#record_consumption before any movement.
# record_batch_consumption is no longer in the permission registry (owners
# only) and is not warehouse-scopable: a role saved before its removal reaches
# no warehouse.
RSpec.describe "Laundry batch consumption — own laundry warehouse only", type: :request do
  let(:business)       { create(:business) }
  let(:other_business) { create(:business) }
  let!(:owner)         { create(:user, :owner, business: business) }
  let(:laundry_branch) { create(:branch, business: business, name: "Wash", branch_type: "laundry") }
  let(:shop_branch)    { create(:branch, business: business, name: "Shop", branch_type: "sales") }
  let(:towel_type)     { business.towel_types.create!(name: "Bath Towel") }
  # An owned (legacy) laundry warehouse, associated with its owner.
  let!(:laundry_wh)    { business.warehouses.create!(name: "Wash – المخزن", kind: "branch", branch: laundry_branch, associated_branch: laundry_branch) }
  let!(:central_wh)    { business.warehouses.create!(name: "Central", kind: "central") }
  let!(:shop_wh)       { business.warehouses.create!(name: "Shop – المخزن", kind: "branch", branch: shop_branch, associated_branch: shop_branch) }
  let!(:foreign_wh)    { other_business.warehouses.create!(name: "Foreign WH") }
  let!(:detergent) do
    business.products.create!(name: "Detergent", sku: "DET-1", unit_of_measure: "kg", initial_cost_price: 20, average_cost_price: 20)
  end

  let!(:batch) do
    [ laundry_wh, central_wh, shop_wh ].each do |warehouse|
      r = business.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
      r.items.build(product: detergent, quantity: 50, unit_cost: 20)
      Inventory::GoodsReceiptPoster.new(r).call
    end
    created = Laundry::LaundryBatchService.create(actor: owner, laundry_branch_id: laundry_branch.id, towel_type_id: towel_type.id)
    batch = created.batch
    Laundry::LaundryBatchService.new(batch).start(actor: owner, input_quantity: 10)
    batch.reload.tap { |b| raise "batch not in progress" unless b.in_progress? }
  end

  # A role saved before the laundry batch permissions left the registry. Its
  # stored scopes name record_batch_consumption too (written straight to the
  # column, as no form can), and its view_inventory reaches every warehouse.
  def legacy_laundry_user
    role = inventory_role!(business, name: "Legacy laundry #{SecureRandom.hex(2)}", permissions: %w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation view_towel_balances],
                                     permission_scopes: { "view_towel_balances" => "all_branches" })
    role.update_columns(permissions: %w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation view_towel_balances manage_laundry_batches record_batch_consumption complete_laundry_batches],
                        permission_scopes: role.permission_scopes.merge("manage_laundry_batches" => "business",
                                                                        "record_batch_consumption" => "selected_warehouses"))
    create(:user, business: business).tap { |user| user.update_column(:permission_role_id, role.id) }
  end

  def consume(quantity: 3, **extra)
    post laundry_laundry_batch_consumptions_path(batch), params: { product_id: detergent.id, quantity: quantity }.merge(extra)
  end

  def consumption_movements = InventoryMovement.where(reason: "laundry_consumption")

  it "consumes from the laundry branch's own warehouse, attributed to the laundry branch" do
    sign_in owner
    expect { consume }.to change { consumption_movements.where(warehouse: laundry_wh).count }.by(1)
    expect(response).to redirect_to(laundry_laundry_batch_path(batch))
    expect(flash[:notice]).to eq(I18n.t("laundry.batches.consumption_recorded"))

    totals = Inventory::ConsumptionLedger.new(business, reasons: Inventory::ConsumptionLedger::ALL_CONSUMPTION).totals_by_branch_product
    expect(totals.keys).to eq([ [ laundry_branch.id, detergent.id ] ])
  end

  it "never takes the warehouse from the request: a forged central / other-location id still uses the associated one" do
    sign_in owner
    [ central_wh, shop_wh, foreign_wh ].each { |wh| consume(warehouse_id: wh.id) }

    expect(consumption_movements.distinct.pluck(:warehouse_id)).to eq([ laundry_wh.id ])
    expect(detergent.stock_in(central_wh)).to eq(50)
    expect(detergent.stock_in(shop_wh)).to eq(50)
  end

  it "shows the laundry's own warehouse read-only — no warehouse choice" do
    sign_in owner
    get laundry_laundry_batch_path(batch)

    page = Nokogiri::HTML(response.body)
    expect(page.at_css("[data-testid='laundry-consumption-warehouse']").text).to eq("Wash – المخزن")
    expect(page.css("select[name='warehouse_id']")).to be_empty
  end

  it "uses central stock only after a Stock Transfer into the laundry warehouse" do
    sign_in owner
    consume(quantity: 50) # empties the laundry warehouse
    consume(quantity: 4)
    expect(flash[:alert]).to be_present
    expect(detergent.stock_in(central_wh)).to eq(50)

    transfer = business.stock_transfers.build(source_warehouse: central_wh, destination_warehouse: laundry_wh, transferred_on: Date.current)
    transfer.items.build(product: detergent, quantity: 10)
    expect(post_stock_transfer(transfer)).to be_ok

    expect { consume(quantity: 4) }.to change { consumption_movements.count }.by(1)
    expect(detergent.stock_in(laundry_wh)).to eq(6)
    expect(detergent.stock_in(central_wh)).to eq(40)
  end

  describe "a Laundry location without an associated warehouse" do
    before { laundry_wh.update_columns(associated_branch_id: nil) } # owned, but not associated

    it "blocks with an instruction to associate one — never the owned, central or another location's warehouse" do
      sign_in owner
      get laundry_laundry_batch_path(batch)
      expect(Nokogiri::HTML(response.body).at_css("[data-testid='laundry-warehouse-missing']").text)
        .to include(I18n.t("laundry.batches.laundry_warehouse_missing_hint", branch: "Wash").split(",").first)

      expect { consume }.not_to change(InventoryMovement, :count)
      expect(flash[:alert]).to eq(I18n.t("laundry.batches.errors.laundry_warehouse_missing"))
    end
  end

  describe "a Laundry location associated with a CENTRAL warehouse (association is not ownership)" do
    before do
      laundry_wh.update_columns(associated_branch_id: nil)
      Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: laundry_branch.id, warehouse_id: central_wh.id)
    end

    it "consumes from that associated warehouse only, attributed to the Laundry location" do
      sign_in owner
      expect { consume }.to change { consumption_movements.where(warehouse: central_wh).count }.by(1)
      expect(detergent.stock_in(laundry_wh)).to eq(50)
      totals = Inventory::ConsumptionLedger.new(business, reasons: Inventory::ConsumptionLedger::ALL_CONSUMPTION).totals_by_branch_product
      expect(totals.keys).to eq([ [ laundry_branch.id, detergent.id ] ])
    end

    it "still requires warehouse access: a legacy laundry role is refused" do
      sign_in legacy_laundry_user
      expect { consume }.not_to change(InventoryMovement, :count)
      expect(flash[:alert]).to eq(I18n.t("laundry.batches.errors.warehouse_not_accessible"))
    end
  end

  describe "a legacy laundry role" do
    let(:user) { legacy_laundry_user }

    before { sign_in user }

    it "reaches no warehouse for record_batch_consumption, though its view permissions reach them all" do
      expect(user.inventory_warehouse_ids(:view_products)).to include(laundry_wh.id, central_wh.id)
      expect(user.inventory_warehouse_ids(:record_batch_consumption)).to eq([])
    end

    it "is refused — owning the laundry warehouse grants no access — with no movement written" do
      expect { consume }.not_to change(InventoryMovement, :count)
      expect(flash[:alert]).to eq(I18n.t("laundry.batches.errors.warehouse_not_accessible"))
    end
  end

  describe "the service refuses on its own (console / other callers)" do
    def record(actor, warehouse = nil)
      Laundry::LaundryBatchService.new(batch).record_consumption(actor: actor, warehouse: warehouse, product: detergent, quantity: 2)
    end

    it "refuses a central warehouse, another branch's and another business's, even for the owner" do
      [ central_wh, shop_wh, foreign_wh ].each do |warehouse|
        result = nil
        expect { result = record(owner, warehouse) }.not_to change(InventoryMovement, :count)
        expect(result.error).to eq(I18n.t("laundry.batches.errors.not_laundry_warehouse", warehouse: laundry_wh.name))
      end
    end

    it "refuses a legacy laundry role before writing any movement" do
      result = nil
      expect { result = record(legacy_laundry_user, laundry_wh) }.not_to change(InventoryMovement, :count)
      expect(result.error).to eq(I18n.t("laundry.batches.errors.warehouse_not_accessible"))
    end

    it "refuses an actor of another business" do
      foreign_owner = create(:user, :owner, business: other_business)
      expect { record(foreign_owner) }.not_to change(InventoryMovement, :count)
    end

    it "records consumption for the owner from the laundry's own warehouse, with or without naming it" do
      expect(record(owner)).to be_ok
      expect(record(owner, laundry_wh)).to be_ok
      expect(consumption_movements.distinct.pluck(:warehouse_id)).to eq([ laundry_wh.id ])
    end
  end
end
