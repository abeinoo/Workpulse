require "rails_helper"

# I5 (owner decision 2026-11-28): "Get Low-Stock Products" (replenishment) is a
# create-only transfer action — exactly the rule of creating the transfer. Since
# 2026-11-29 (owner decision + approval) that is: the DESTINATION inside
# create_stock_transfers' OWN warehouse scope, the source any warehouse of the
# business. An approve or edit-pending scope never widens it. The read-only availability lookup keeps
# its combined create / edit-pending / approve scope (it serves those screens).
RSpec.describe "Stock transfer replenishment — create scope only (I5)", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:source)  { business.warehouses.create!(name: "Source WH") }
  let!(:dest)    { business.warehouses.create!(name: "Dest WH") }
  let!(:foreign_wh) { other.warehouses.create!(name: "Foreign WH") }
  let!(:product) { business.products.create!(name: "Shampoo", sku: "SH-RPL", initial_cost_price: 10, average_cost_price: 10) }

  before do
    InventoryMovement.create!(business: business, product: product, warehouse: source, direction: :in, reason: :opening_balance,
                              quantity: 50, unit_cost: 10, occurred_on: Date.current)
    ProductWarehouseSetting.create!(product: product, warehouse: dest, business: business, low_stock_level: 5, reorder_quantity: 12)
  end

  # create_stock_transfers reaches `create`; approve_stock_transfers reaches `approve`.
  def transfer_user(create:, approve: [])
    perms = %i[view_stock_transfers create_stock_transfers] + (approve.any? ? %i[approve_stock_transfers] : [])
    user_with_stock_permissions(business, *perms).tap do |user|
      select_warehouses!(user.permission_role, create, permissions: %w[view_stock_transfers create_stock_transfers])
      select_warehouses!(user.permission_role, approve, permissions: %w[approve_stock_transfers]) if approve.any?
    end
  end

  def replenish(from: source, to: dest) = get(replenishment_inventory_stock_transfers_path(source_warehouse_id: from.id, destination_warehouse_id: to.id))
  def availability(from: source, to: dest) = get(availability_inventory_stock_transfers_path(source_warehouse_id: from.id, destination_warehouse_id: to.id,
                                                                                               product_ids: [ product.id ]))
  def suggested = Nokogiri::HTML(response.body).css("[data-replenishment-row]")

  it "serves replenishment when create's own scope reaches both ends" do
    sign_in transfer_user(create: [ source, dest ])
    replenish
    expect(response).to have_http_status(:ok)
    expect(suggested.size).to eq(1)
  end

  it "refuses replenishment when only the APPROVE scope reaches the destination — no suggestion leaks" do
    sign_in transfer_user(create: [ source ], approve: [ source, dest ])
    replenish
    expect(response).to redirect_to(root_path)
    expect(response.body).not_to include("data-replenishment-row")
  end

  it "keeps the availability lookup on its combined scope (approve reaches both ends)" do
    sign_in transfer_user(create: [ source ], approve: [ source, dest ])
    availability
    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body)["products"]).to be_present
  end

  it "refuses replenishment for a forged or foreign end (a reversed pair is now judged by its destination)" do
    sign_in transfer_user(create: [ source ], approve: [ source, dest ])
    replenish(from: dest, to: source) # destination Source WH is in the create scope (2026-11-29)
    expect(response).to have_http_status(:ok)
    replenish(to: foreign_wh)
    expect(response).not_to have_http_status(:ok)
    replenish(from: foreign_wh, to: source)
    expect(response).not_to have_http_status(:ok)
    get replenishment_inventory_stock_transfers_path(source_warehouse_id: source.id, destination_warehouse_id: "#{dest.id} OR 1=1")
    expect(response).not_to have_http_status(:ok)
  end

  it "follows a create-scope change on the next request" do
    user = transfer_user(create: [ source ], approve: [ source, dest ])
    sign_in user
    replenish
    expect(response).to redirect_to(root_path)
    select_warehouses!(user.permission_role, [ source, dest ], permissions: %w[view_stock_transfers create_stock_transfers])
    replenish
    expect(response).to have_http_status(:ok)
  end

  it "lets the owner replenish between any of their warehouses" do
    sign_in owner
    replenish
    expect(response).to have_http_status(:ok)
  end
end
