require "rails_helper"

# 2026-12-01: "Exclude this product from this warehouse" on the product Edit
# page is open to Manage Products — in manage_products' OWN (optional)
# warehouse scope (Branch warehouse or Selected warehouses on the role),
# never a view scope, never every warehouse, never manage_inventory. The card
# shows the checkbox only where ProductWarehouseSettingPolicy#exclude? passes,
# and every write path (the card's endpoints and the Edit page's one Save)
# refuses any other warehouse. Thresholds and every other inventory operation
# stay closed.
RSpec.describe "Product exclusion by Manage Products (own warehouse scope)", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }

  def sales_warehouse(name)
    business.warehouses.create!(name: name, kind: "branch", branch: create(:branch, business: business, name: "#{name} branch"))
  end

  let!(:nasr)    { sales_warehouse("Nasr City") }
  let!(:shubra)  { sales_warehouse("Shubra") }
  let!(:maadi)   { sales_warehouse("Maadi") }
  let!(:central) { business.warehouses.create!(name: "Central WH", kind: "central") }
  let!(:foreign) { other.warehouses.create!(name: "Foreign WH", kind: "central") }
  let!(:product) { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10) }

  # Catalogue only: View Products (its own mandatory scope: every warehouse)
  # + Manage Products. No view_warehouses, no manage_warehouses, no
  # manage_inventory, no operation permission.
  def product_manager(name: "Products")
    user_with_stock_permissions(business, :view_products, :manage_products, name: name)
  end

  def actor(user) = User.find(user.id)

  # Signs in and settles the session with one harmless request: a Devise test
  # sign-in only takes hold once a request completes normally, so a request
  # answered 404 would otherwise leave the next one signed out.
  def act_as(user)
    sign_in user
    get root_path
  end

  def doc = Nokogiri::HTML(response.body)
  def card(warehouse) = doc.at_css(%([data-testid="availability-card-#{warehouse.id}"]))
  def checkbox(warehouse) = card(warehouse)&.at_css("[data-testid='exclude-#{warehouse.id}']")
  def row(warehouse) = ProductWarehouseSetting.find_by(product: product, warehouse: warehouse)
  def snapshot = ProductWarehouseSetting.order(:id).pluck(:id, :warehouse_id, :status, :low_stock_level, :reorder_quantity)

  def exclude(warehouse)
    post availability_exclusion_inventory_product_path(product), params: { warehouse_id: warehouse.id, return_to: "product_edit" }
  end

  def include_again(warehouse)
    post availability_inclusion_inventory_product_path(product), params: { warehouse_id: warehouse.id, return_to: "product_edit" }
  end

  def save_all(availability)
    patch inventory_product_path(product), params: { product: { name: product.name, sku: product.sku }, availability: availability }
  end

  def excluded_by_owner!(warehouse)
    expect(Inventory::ProductAvailabilityManager.new(actor: owner).exclude(product_id: product.id, warehouse_id: warehouse.id)).to be_ok
  end

  describe "the permission model" do
    it "excludes through manage_warehouses or manage_products, each in its own scope — never manage_inventory" do
      expect(Inventory::WarehousePermissions::PRODUCT_EXCLUSION).to eq(%w[manage_warehouses manage_products])
      expect(Inventory::WarehousePermissions::PRODUCT_AVAILABILITY).to eq(%w[manage_warehouses]) # thresholds unchanged
    end
  end

  describe "assigned to ONE warehouse (Selected warehouses: Nasr City)" do
    let(:user) { product_manager.tap { grant_optional_scope!(_1, :manage_products, warehouses: [ nasr ]) } }

    before { act_as user }

    it "shows the Exclude option on that warehouse's card only, with read-only thresholds" do
      get edit_inventory_product_path(product)
      expect(response).to have_http_status(:ok)

      expect(checkbox(nasr)).to be_present
      expect(card(nasr).text).to include(I18n.t("product_availability.section.exclude_label"))
      expect(card(nasr).at_css("#pws-#{nasr.id}-low")).to be_nil # thresholds stay Manage Warehouses'
      expect(card(nasr).at_css("[data-testid='unsaved-#{nasr.id}']")).to be_nil
      [ shubra, maadi, central ].each { expect(card(_1)).to be_nil }
      expect(response.body).not_to include("Shubra", "Maadi")
    end

    it "excludes and includes again through the card's endpoints, audited" do
      get availability_exclusion_inventory_product_path(product, warehouse_id: nasr.id, return_to: "product_edit")
      expect(response).to have_http_status(:ok)

      exclude(nasr)
      expect(response).to redirect_to(edit_inventory_product_path(product, anchor: "availability"))
      expect(row(nasr)).to have_attributes(status: "inactive", status_changed_by_id: user.id)
      expect(AuditLog.where(auditable: row(nasr), action: "availability_deactivate", actor_id: user.id)).to exist

      include_again(nasr)
      expect(response).to redirect_to(edit_inventory_product_path(product, anchor: "availability"))
      expect(row(nasr).reload).to be_status_active
      expect(AuditLog.where(auditable: row(nasr), action: "availability_reactivate", actor_id: user.id)).to exist
    end

    it "excludes and includes again through the Edit page's one Save" do
      save_all(nasr.id.to_s => { excluded: "1" })
      expect(response).to redirect_to(inventory_product_path(product))
      expect(row(nasr)).to be_status_inactive

      save_all(nasr.id.to_s => { excluded: "0" })
      expect(response).to redirect_to(inventory_product_path(product))
      expect(row(nasr).reload).to be_status_active
    end

    it "refuses a crafted request for a warehouse outside the scope — nothing is written" do
      excluded_by_owner!(shubra)
      before = snapshot

      get availability_exclusion_inventory_product_path(product, warehouse_id: maadi.id, return_to: "product_edit")
      expect(response).to have_http_status(:not_found)
      exclude(maadi)
      expect(response).to have_http_status(:not_found)
      include_again(shubra)
      expect(response).to have_http_status(:not_found)
      exclude(foreign)
      expect(response).to have_http_status(:not_found)
      expect(snapshot).to eq(before)

      save_all(maadi.id.to_s => { excluded: "1" })
      expect(response).to have_http_status(:unprocessable_entity)
      save_all(shubra.id.to_s => { excluded: "0" })
      expect(response).to have_http_status(:unprocessable_entity)
      save_all(foreign.id.to_s => { excluded: "1" })
      expect(response).to have_http_status(:unprocessable_entity)
      expect(snapshot).to eq(before)
    end

    it "is refused thresholds, even in its own warehouse" do
      before = snapshot
      patch availability_settings_inventory_product_path(product), params: {
        warehouse_id: nasr.id, return_to: "product_edit", product_warehouse_setting: { low_stock_level: "4", reorder_quantity: "1" }
      }
      expect(response).to redirect_to(root_path) # not admitted: the thresholds endpoint is not an exclusion action
      save_all(nasr.id.to_s => { low_stock_level: "4", reorder_quantity: "1", excluded: "0" })
      expect(response).to have_http_status(:unprocessable_entity)
      expect(snapshot).to eq(before)
    end

    it "gains no unrelated inventory operation" do
      [ new_inventory_stock_count_path, new_inventory_stock_issue_path, new_inventory_stock_transfer_path,
        inventory_warehouse_product_availabilities_path(nasr) ].each do |path|
        get path
        expect(response).not_to have_http_status(:ok), path
      end
      me = actor(user)
      expect(ProductWarehouseSettingPolicy.new(me, nasr).manage?).to be(false)
      expect(ProductWarehouseSettingPolicy.new(me, nasr).show?).to be(false)
      expect(me.inventory_warehouse_ids(*Inventory::WarehousePermissions::MANAGE_WAREHOUSES)).to eq([])
      expect(Inventory::StockIssueAuthorization.permits?(me, :create)).to be(false)
      expect(Inventory::StockTransferAuthorization.permits?(me, :create)).to be(false)
    end
  end

  describe "assigned to TWO warehouses (Selected warehouses: Nasr City, Shubra)" do
    let(:user) { product_manager.tap { grant_optional_scope!(_1, :manage_products, warehouses: [ nasr, shubra ]) } }

    before { act_as user }

    it "offers Exclude on exactly those two cards and excludes / includes in both" do
      get edit_inventory_product_path(product)
      expect([ checkbox(nasr), checkbox(shubra) ]).to all(be_present)
      [ maadi, central ].each { expect(card(_1)).to be_nil }

      save_all(nasr.id.to_s => { excluded: "1" }, shubra.id.to_s => { excluded: "1" })
      expect([ row(nasr), row(shubra) ]).to all(be_status_inactive)
      save_all(nasr.id.to_s => { excluded: "0" }, shubra.id.to_s => { excluded: "0" })
      expect([ row(nasr).reload, row(shubra).reload ]).to all(be_status_active)
    end

    it "refuses the whole Save when one card is outside the scope (all or nothing)" do
      before = snapshot
      save_all(nasr.id.to_s => { excluded: "1" }, maadi.id.to_s => { excluded: "1" })
      expect(response).to have_http_status(:unprocessable_entity)
      expect(snapshot).to eq(before)
    end
  end

  describe "assigned to MULTIPLE warehouses (Selected warehouses: Nasr City, Maadi, Central)" do
    let(:user) { product_manager.tap { grant_optional_scope!(_1, :manage_products, warehouses: [ nasr, maadi, central ]) } }

    it "allows exactly the assigned warehouses" do
      policy = ->(warehouse) { ProductWarehouseSettingPolicy.new(actor(user), warehouse).exclude? }
      expect([ nasr, maadi, central ].map(&policy)).to all(be(true))
      expect([ shubra, foreign ].map(&policy)).to all(be(false))

      act_as user
      get edit_inventory_product_path(product)
      expect([ checkbox(nasr), checkbox(maadi), checkbox(central) ]).to all(be_present)
      expect(card(shubra)).to be_nil
    end
  end

  describe "Branch warehouse scope (today's shift at Shubra)" do
    let(:user) do
      product_manager.tap do |u|
        grant_optional_scope!(u, :manage_products, scope: "branch_warehouse")
        create(:shift_assignment, user: u, branch: shubra.branch)
      end
    end

    it "excludes only in the branch warehouse of the user's shift branch" do
      act_as user
      get edit_inventory_product_path(product)
      expect(checkbox(shubra)).to be_present
      expect(card(nasr)).to be_nil

      exclude(shubra)
      expect(row(shubra)).to be_status_inactive
      exclude(nasr)
      expect(response).to have_http_status(:not_found)
      expect(row(nasr)).to be_nil
    end
  end

  describe "without an exclusion scope" do
    it "Manage Products with no scope (the default) excludes nowhere" do
      user = product_manager
      expect(actor(user).inventory_warehouse_ids(:manage_products)).to eq([])
      act_as user
      get edit_inventory_product_path(product)
      expect(response).to have_http_status(:ok) # the catalogue stays business-wide
      expect(doc.css("[data-testid^='exclude-']")).to be_empty

      exclude(nasr)
      expect(response).to have_http_status(:not_found)
      save_all(nasr.id.to_s => { excluded: "1" })
      expect(response).to have_http_status(:unprocessable_entity)
      expect(ProductWarehouseSetting.count).to eq(0)
    end

    it "never borrows the View Products scope (which reaches every warehouse here)" do
      user = product_manager
      expect(actor(user).inventory_warehouse_ids(:view_products)).to include(nasr.id, shubra.id)
      expect(ProductWarehouseSettingPolicy.new(actor(user), nasr).exclude?).to be(false)
    end
  end

  describe "users without Manage Products" do
    it "a viewer of products and warehouses is refused (no write either way)" do
      user = user_with_stock_permissions(business, *inventory_viewer_permissions, name: "Viewer")
      act_as user
      get inventory_product_path(product)
      expect(response).to have_http_status(:ok)

      exclude(nasr)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(ProductWarehouseSetting.count).to eq(0)

      excluded_by_owner!(shubra)
      include_again(shubra)
      expect(row(shubra).reload).to be_status_inactive
    end

    it "a View Products-only user is not admitted to the exclusion endpoints" do
      user = user_with_stock_permissions(business, :view_products, name: "View only")
      act_as user
      exclude(nasr)
      expect(response).to redirect_to(root_path)
      expect(ProductWarehouseSetting.count).to eq(0)
    end

    it "manage_inventory alone never excludes (narrow operation)" do
      user = user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_inventory, name: "Inventory")
      expect(ProductWarehouseSettingPolicy.new(actor(user), nasr).exclude?).to be(false)
      expect(Inventory::ProductAvailabilityManager.new(actor: actor(user))
               .exclude(product_id: product.id, warehouse_id: nasr.id).error).to eq(:not_authorized)
    end
  end

  it "keeps Manage Warehouses excluding in its own scope" do
    user = user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_warehouses, warehouses: [ nasr ], name: "WH")
    expect(ProductWarehouseSettingPolicy.new(actor(user), nasr).exclude?).to be(true)
    expect(ProductWarehouseSettingPolicy.new(actor(user), shubra).exclude?).to be(false)
  end
end
