require "rails_helper"

# Locations redesign — the Location Create / Edit / Show screens and their
# optional associated warehouse (docs/architecture/location-warehouse-association.md).
RSpec.describe "Admin: Location form and its optional associated warehouse", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:central) { business.warehouses.create!(name: "Central Store", kind: "central") }
  let!(:spare)   { business.warehouses.create!(name: "Spare Store", kind: "central") }
  let!(:taken)   { business.warehouses.create!(name: "Nasr Store", kind: "central") }

  before do
    Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: nasr.id, warehouse_id: taken.id)
    sign_in owner
  end

  def page = Nokogiri::HTML(response.body)
  def options = page.css("select#branch_associated_warehouse_id option").map { |o| [ o.text.strip, o["value"], o["selected"].present? ] }
  def linked(branch) = Warehouse.where(associated_branch_id: branch.id).pluck(:name)

  def location_params(name: "Laundry One", type: "laundry", **extra)
    { branch: { name: name, branch_type: type, address: "Street 1" }.merge(extra) }
  end

  describe "new" do
    it "offers No warehouse plus only unassociated warehouses, with the no-access explanation" do
      get new_admin_branch_path
      expect(options.map(&:first)).to eq([ I18n.t("admin.branches.form.warehouse_none"), "Central Store", "Spare Store" ])
      expect(page.at_css("#branch_associated_warehouse_hint").text).to eq(I18n.t("admin.branches.form.warehouse_hint"))
      expect(response.body).not_to include("Nasr Store")
    end

    it "shows the empty state when every warehouse is taken" do
      [ central, spare ].each { |w| w.update!(status: "inactive") }
      get new_admin_branch_path
      expect(page.at_css("[data-testid='location-warehouse-empty']")).to be_present
    end

    it "speaks of Locations, in Arabic too" do
      owner.update_column(:preferred_locale, "ar")
      get new_admin_branch_path
      expect(response.body).to include("مقر جديد", "نوع المقر", "المخزن المرتبط", "بلا مخزن")
    end
  end

  describe "create" do
    it "creates a location without a warehouse" do
      post admin_branches_path, params: location_params(associated_warehouse_id: "")
      branch = business.branches.find_by!(name: "Laundry One")
      expect(linked(branch)).to be_empty
    end

    it "creates a location associated with the chosen warehouse" do
      post admin_branches_path, params: location_params(associated_warehouse_id: central.id)
      expect(linked(business.branches.find_by!(name: "Laundry One"))).to eq([ "Central Store" ])
    end

    it "refuses a warehouse associated with another location — and creates nothing" do
      expect { post admin_branches_path, params: location_params(associated_warehouse_id: taken.id) }
        .not_to change(Branch, :count)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include(CGI.escapeHTML(I18n.t("inventory.location_warehouses.errors.warehouse_taken")))
      expect(options.find { |_, value, _| value == taken.id.to_s }).to be_nil
    end

    it "refuses a forged warehouse of another business" do
      foreign = other.warehouses.create!(name: "Foreign", kind: "central")
      expect { post admin_branches_path, params: location_params(associated_warehouse_id: foreign.id) }.not_to change(Branch, :count)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(foreign.reload.associated_branch_id).to be_nil
    end
  end

  describe "edit / update" do
    before { Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: shubra.id, warehouse_id: central.id) }

    it "pre-selects the current warehouse and still lists it" do
      get edit_admin_branch_path(shubra)
      expect(options.find { |_, _, selected| selected }&.first).to eq("Central Store")
    end

    it "keeps the association when other fields change" do
      patch admin_branch_path(shubra), params: { branch: { name: "Shubra 2", associated_warehouse_id: central.id } }
      expect(linked(shubra)).to eq([ "Central Store" ])
      expect(shubra.reload.name).to eq("Shubra 2")
    end

    it "leaves the association alone when the field is not sent" do
      patch admin_branch_path(shubra), params: { branch: { name: "Shubra 3" } }
      expect(linked(shubra)).to eq([ "Central Store" ])
    end

    it "replaces it with another available warehouse" do
      patch admin_branch_path(shubra), params: { branch: { associated_warehouse_id: spare.id } }
      expect(linked(shubra)).to eq([ "Spare Store" ])
      expect(central.reload.associated_branch_id).to be_nil
    end

    it "removes it" do
      patch admin_branch_path(shubra), params: { branch: { associated_warehouse_id: "" } }
      expect(linked(shubra)).to be_empty
    end

    it "rolls the whole edit back when the warehouse is refused" do
      patch admin_branch_path(shubra), params: { branch: { name: "Renamed", associated_warehouse_id: taken.id } }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(shubra.reload.name).to eq("Shubra")
      expect(linked(shubra)).to eq([ "Central Store" ])
      expect(options.map(&:first)).not_to include("Nasr Store") # never offered, even after it was submitted
    end

    it "shows the associated warehouse's name (never its stock) on the location page" do
      get admin_branch_path(shubra)
      expect(page.at_css("[data-testid='location-associated-warehouse']").text).to include("Central Store")
      get admin_branch_path(create(:branch, business: business, name: "Bare"))
      expect(page.at_css("[data-testid='location-associated-warehouse']").text).to include(I18n.t("admin.branches.no_associated_warehouse"))
    end
  end

  # The NotRegistered incident: the edit page reaches Inventory only through the
  # handler registered at boot (no stub here), for every kind of location.
  describe "edit page through the registered handler" do
    it "uses the Inventory implementation wired by the composition root" do
      expect(OrganizationAccess::LocationWarehouse.handler).to eq(Inventory::LocationWarehouseAssociation)
    end

    it "opens for a location without a warehouse, offering No warehouse first" do
      get edit_admin_branch_path(shubra)
      expect(response).to have_http_status(:ok)
      expect(options.first).to eq([ "No warehouse", "", false ]) # first, so the browser's default
      expect(options.map(&:last)).to all(be(false))
      expect(options.map(&:first)).to include("Central Store", "Spare Store")
      expect(options.map(&:first)).not_to include("Nasr Store")
    end

    it "opens for a location that already has one, and for a non-sales location" do
      get edit_admin_branch_path(nasr)
      expect(response).to have_http_status(:ok)
      expect(options.find { |_, _, selected| selected }&.first).to eq("Nasr Store")

      wash = create(:branch, business: business, name: "Wash", branch_type: "laundry")
      get edit_admin_branch_path(wash)
      expect(response).to have_http_status(:ok)
      expect(page.css("select#branch_associated_warehouse_id")).to be_present
    end

    it "opens in Arabic" do
      owner.update_column(:preferred_locale, "ar")
      get edit_admin_branch_path(shubra)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("المخزن المرتبط", "بلا مخزن")
    end
  end

  it "is closed to a user without manage_branches" do
    viewer = user_with_stock_permissions(business, *inventory_viewer_permissions)
    sign_in viewer
    patch admin_branch_path(shubra), params: { branch: { associated_warehouse_id: spare.id } }
    expect(linked(shubra)).to be_empty
  end
end
