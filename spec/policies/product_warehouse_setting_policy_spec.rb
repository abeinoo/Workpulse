require "rails_helper"

RSpec.describe ProductWarehouseSettingPolicy do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:central)    { business.warehouses.create!(name: "Main Warehouse", kind: "central") }
  let!(:nasr_wh)    { business.warehouses.create!(name: "Nasr City WH", kind: "central") }
  let!(:foreign_wh) { other.warehouses.create!(name: "Foreign") }
  let(:product)  { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 1, average_cost_price: 1) }
  let(:foreign_product) { other.products.create!(name: "X", sku: "X-1", initial_cost_price: 1, average_cost_price: 1) }
  let!(:central_row) { product.product_warehouse_settings.create!(warehouse: central, low_stock_level: 3, reorder_quantity: 10) }
  let!(:nasr_row)    { product.product_warehouse_settings.create!(warehouse: nasr_wh, low_stock_level: 5, reorder_quantity: 15) }
  let!(:foreign_row) { foreign_product.product_warehouse_settings.create!(warehouse: foreign_wh, low_stock_level: 1, reorder_quantity: 1) }

  def user_with(*permissions, assigned: [])
    user_with_stock_permissions(business, *permissions).tap do |user|
      assigned.each { |warehouse| assign_warehouse!(user, warehouse) }
    end
  end

  def policy(user, record) = described_class.new(User.find(user.id), record)

  # 2026-11-29: availability is managed by Manage Warehouses only; the
  # retired manage_product_availability is recognized nowhere.
  it "is managed by Manage Warehouses only; manage_product_availability is retired" do
    expect(PermissionRole::PERMISSION_GROUPS.values.flatten).not_to include("manage_product_availability")
    expect(PermissionRole::RETIRED_PERMISSIONS).to include("manage_product_availability")
    expect(Inventory::WarehousePermissions::PRODUCT_AVAILABILITY).to eq(%w[manage_warehouses])
  end

  describe "a warehouse-scoped holder of manage_warehouses (assigned to Main only)" do
    let(:user) { user_with(*inventory_viewer_permissions, :manage_warehouses, assigned: [ central ]) }

    it "manages pairs and adds products in its own warehouse" do
      expect(policy(user, central_row).manage?).to be(true)
      expect(policy(user, central).manage?).to be(true)
    end

    it "cannot manage another warehouse of the business" do
      expect(policy(user, nasr_row).manage?).to be(false)
      expect(policy(user, nasr_wh).manage?).to be(false)
      expect(policy(user, nasr_row).show?).to be(false)
    end

    it "cannot reach another business" do
      expect(policy(user, foreign_row).manage?).to be(false)
      expect(policy(user, foreign_wh).manage?).to be(false)
    end

    it "sees only its warehouse's pairs" do
      expect(Pundit.policy_scope!(User.find(user.id), ProductWarehouseSetting)).to contain_exactly(central_row)
    end
  end

  it "manage_products or manage_inventory alone does not grant it" do
    user = user_with(*inventory_viewer_permissions, :view_products, :manage_products, :manage_inventory)
    expect(policy(user, central_row).manage?).to be(false)
    expect(policy(user, ProductWarehouseSetting).bulk_manage?).to be(false)
    expect(policy(user, central_row).show?).to be(true)
  end

  it "a holder whose role selects every warehouse manages each pair of the business, never another business's" do
    user = user_with(*inventory_viewer_permissions, :manage_warehouses)
    expect(policy(user, nasr_row).manage?).to be(true)
    expect(policy(user, foreign_row).manage?).to be(false)
  end

  it "a holder whose Selected Warehouses list is empty reaches none" do
    user = user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_warehouses, warehouses: [])
    expect(policy(user, central_row).manage?).to be(false)
    expect(Pundit.policy_scope!(User.find(user.id), ProductWarehouseSetting)).to be_empty
  end

  it "the owner manages every pair of the business, never another business's" do
    owner = create(:user, :owner, business: business)
    expect(policy(owner, nasr_row).manage?).to be(true)
    expect(policy(owner, foreign_row).manage?).to be(false)
  end

  it "refuses an unrelated record" do
    owner = create(:user, :owner, business: business)
    expect(policy(owner, product).manage?).to be(false)
  end

  # 2026-12-01: Exclude / include a product (#exclude?) — Manage Warehouses or
  # Manage Products, each in its OWN warehouse scope; manage_products' scope
  # is optional (none = no warehouse). #manage? (thresholds) is unchanged.
  describe "#exclude?" do
    let(:products_user) { user_with(:view_products, :manage_products) }

    it "Manage Products with Selected warehouses: exactly those warehouses, never thresholds" do
      grant_optional_scope!(products_user, :manage_products, warehouses: [ central ])
      expect(policy(products_user, central).exclude?).to be(true)
      expect(policy(products_user, central_row).exclude?).to be(true)
      expect(policy(products_user, nasr_wh).exclude?).to be(false)
      expect(policy(products_user, foreign_wh).exclude?).to be(false)
      expect(policy(products_user, central).manage?).to be(false)
      expect(policy(products_user, central).show?).to be(false)
    end

    it "Manage Products with two Selected warehouses: both" do
      grant_optional_scope!(products_user, :manage_products, warehouses: [ central, nasr_wh ])
      expect([ central, nasr_wh ].map { policy(products_user, _1).exclude? }).to eq([ true, true ])
    end

    it "Manage Products without a scope: nowhere (View Products' scope is never borrowed)" do
      expect(User.find(products_user.id).inventory_warehouse_ids(:view_products)).to include(central.id, nasr_wh.id)
      expect(policy(products_user, central).exclude?).to be(false)
    end

    it "a scope without the permission grants nothing" do
      user = user_with(:view_products, :manage_products)
      grant_optional_scope!(user, :manage_products, warehouses: [ central ])
      user.permission_role.update!(permissions: %w[view_products])
      expect(policy(user, central).exclude?).to be(false)
    end

    it "Manage Warehouses in its own scope; manage_inventory never" do
      wh = user_with(*inventory_viewer_permissions, :manage_warehouses, assigned: [ central ])
      expect(policy(wh, central).exclude?).to be(true)
      expect(policy(wh, nasr_wh).exclude?).to be(false)
      inv = user_with(*inventory_viewer_permissions, :manage_inventory)
      expect(policy(inv, central).exclude?).to be(false)
    end

    it "owners exclude in every warehouse of their own business only" do
      owner = create(:user, :owner, business: business)
      expect(policy(owner, nasr_wh).exclude?).to be(true)
      expect(policy(owner, foreign_wh).exclude?).to be(false)
      expect(policy(owner, ProductWarehouseSetting).exclude?).to be(false)
    end
  end
end
