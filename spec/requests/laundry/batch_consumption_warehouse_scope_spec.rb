require "rails_helper"

# Laundry batch material consumption posts an OUT inventory movement, so the
# warehouse it draws from must be one the user reaches for
# record_batch_consumption (User#inventory_warehouse_ids) — enforced in the
# controller (policy scope) and again in Laundry::LaundryBatchService
# #record_consumption before any movement is written. record_batch_consumption
# is no longer in the permission registry (owners only) and is not
# warehouse-scopable (2026-11-27): a role saved before its removal still holds
# it, but it can carry no warehouse scope, so that role reaches no warehouse —
# whatever its stored scopes say, and whatever its other permissions reach.
RSpec.describe "Laundry batch consumption — warehouse scope", type: :request do
  let(:business)       { create(:business) }
  let(:other_business) { create(:business) }
  let!(:owner)         { create(:user, :owner, business: business) }
  let(:laundry_branch) { create(:branch, business: business, branch_type: "laundry") }
  let(:towel_type)     { business.towel_types.create!(name: "Bath Towel") }
  let!(:laundry_wh)    { business.warehouses.create!(name: "Laundry Warehouse") }
  let!(:nasr_wh)       { business.warehouses.create!(name: "Nasr City WH") }
  let!(:foreign_wh)    { other_business.warehouses.create!(name: "Foreign WH") }
  let!(:detergent) do
    business.products.create!(name: "Detergent", sku: "DET-1", unit_of_measure: "kg", initial_cost_price: 20, average_cost_price: 20)
  end

  let!(:batch) do
    [ laundry_wh, nasr_wh ].each do |warehouse|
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
                                     permission_scopes: { "view_towel_balances" => "business" })
    role.update_columns(permissions: %w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation view_towel_balances manage_laundry_batches record_batch_consumption complete_laundry_batches],
                        permission_scopes: role.permission_scopes.merge("manage_laundry_batches" => "business",
                                                                        "record_batch_consumption" => "selected_warehouses"))
    create(:user, business: business).tap { |user| user.update_column(:permission_role_id, role.id) }
  end

  def consume(warehouse_id, quantity: 3)
    post laundry_laundry_batch_consumptions_path(batch), params: { product_id: detergent.id, warehouse_id: warehouse_id, quantity: quantity }
  end

  def consumption_movements = InventoryMovement.where(reason: "laundry_consumption")

  it "lets the owner consume from a warehouse of the business" do
    sign_in owner
    expect { consume(laundry_wh.id) }.to change { consumption_movements.where(warehouse: laundry_wh).count }.by(1)
    expect(response).to redirect_to(laundry_laundry_batch_path(batch))
    expect(flash[:notice]).to eq(I18n.t("laundry.batches.consumption_recorded"))
  end

  describe "a legacy laundry role" do
    let(:user) { legacy_laundry_user }

    before { sign_in user }

    it "reaches no warehouse for record_batch_consumption, though view_inventory reaches them all" do
      expect(user.inventory_warehouse_ids(:view_products)).to include(laundry_wh.id, nasr_wh.id)
      expect(user.inventory_warehouse_ids(:record_batch_consumption)).to eq([])
    end

    it "is refused every warehouse of the business, with no movement written" do
      [ laundry_wh, nasr_wh ].each do |warehouse|
        expect { consume(warehouse.id) }.not_to change(InventoryMovement, :count)
        expect(response).to redirect_to(root_path)
        expect(flash[:alert]).to eq(I18n.t("flash.not_authorized"))
      end
    end

    it "is refused another business's warehouse and an unknown id, with no movement written" do
      [ foreign_wh.id, 0 ].each do |id|
        expect { consume(id) }.not_to change(InventoryMovement, :count)
        expect(response).to redirect_to(root_path)
      end
    end
  end

  describe "the service refuses on its own (console / other callers)" do
    let(:user) { legacy_laundry_user }

    def record(actor, warehouse)
      Laundry::LaundryBatchService.new(batch).record_consumption(actor: actor, warehouse: warehouse, product: detergent, quantity: 2)
    end

    it "refuses a legacy laundry role before writing any movement" do
      result = nil
      expect { result = record(user, laundry_wh) }.not_to change(InventoryMovement, :count)
      expect(result).not_to be_ok
      expect(result.error).to eq(I18n.t("laundry.batches.errors.warehouse_not_accessible"))
    end

    it "refuses another business's warehouse even for the owner" do
      expect { record(owner, foreign_wh) }.not_to change(InventoryMovement, :count)
    end

    it "refuses an actor of another business" do
      foreign_owner = create(:user, :owner, business: other_business)
      expect { record(foreign_owner, laundry_wh) }.not_to change(InventoryMovement, :count)
    end

    it "records consumption for the owner" do
      expect(record(owner, laundry_wh)).to be_ok
    end
  end
end
