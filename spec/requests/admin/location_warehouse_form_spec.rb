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
    it "offers only No warehouse and Create a new warehouse — never an existing warehouse — with the no-access explanation" do
      get new_admin_branch_path
      expect(options.map(&:first)).to eq([ I18n.t("admin.branches.form.warehouse_none"), I18n.t("admin.branches.form.warehouse_create_new") ])
      expect(page.at_css("#branch_associated_warehouse_hint").text).to eq(I18n.t("admin.branches.form.warehouse_hint"))
      expect(response.body).not_to include("Central Store", "Spare Store", "Nasr Store")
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

    it "refuses selecting an existing unlinked warehouse — and creates nothing" do
      expect { post admin_branches_path, params: location_params(associated_warehouse_id: central.id) }
        .not_to change(Branch, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(CGI.unescapeHTML(response.body)).to include(I18n.t("inventory.location_warehouses.errors.association_immutable"))
      expect(central.reload.associated_branch_id).to be_nil
    end

    it "refuses another Location's warehouse — and never moves it" do
      expect { post admin_branches_path, params: location_params(associated_warehouse_id: taken.id) }
        .not_to change(Branch, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(taken.reload.associated_branch_id).to eq(nasr.id)
      expect(options.find { |_, value, _| value == taken.id.to_s }).to be_nil
    end

    it "refuses a forged warehouse of another business" do
      foreign = other.warehouses.create!(name: "Foreign", kind: "central")
      expect { post admin_branches_path, params: location_params(associated_warehouse_id: foreign.id) }.not_to change(Branch, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(foreign.reload.associated_branch_id).to be_nil
    end
  end

  describe "edit / update of a Location that has a warehouse" do
    before { Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: shubra.id, warehouse_id: central.id) }

    it "shows the warehouse read-only — no select, no create option" do
      get edit_admin_branch_path(shubra)
      expect(page.at_css("[data-testid='location-warehouse-current']").text).to include("Central Store")
      expect(page.at_css("select#branch_associated_warehouse_id")).to be_nil
      expect(page.at_css("#branch_new_warehouse_name")).to be_nil
      expect(response.body).to include(CGI.escapeHTML(I18n.t("admin.branches.form.warehouse_fixed_hint")))
    end

    it "keeps the association when other fields change (the field is not sent)" do
      patch admin_branch_path(shubra), params: { branch: { name: "Shubra 3" } }
      expect(linked(shubra)).to eq([ "Central Store" ])
      expect(shubra.reload.name).to eq("Shubra 3")
    end

    it "never clears it: a forged blank choice leaves it linked" do
      patch admin_branch_path(shubra), params: { branch: { name: "Shubra 2", associated_warehouse_id: "" } }
      expect(linked(shubra)).to eq([ "Central Store" ])
      expect(shubra.reload.name).to eq("Shubra 2")
      expect(AuditLog.where(action: "dissociate_location")).to be_empty
    end

    it "never replaces it with another warehouse: refused, the whole edit rolled back" do
      patch admin_branch_path(shubra), params: { branch: { name: "Renamed", associated_warehouse_id: spare.id } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(shubra.reload.name).to eq("Shubra")
      expect(linked(shubra)).to eq([ "Central Store" ])
      expect(spare.reload.associated_branch_id).to be_nil
    end

    it "never takes another Location's warehouse" do
      patch admin_branch_path(shubra), params: { branch: { associated_warehouse_id: taken.id } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(linked(shubra)).to eq([ "Central Store" ])
      expect(linked(nasr)).to eq([ "Nasr Store" ])
    end

    it "never replaces it with a new warehouse" do
      expect { patch admin_branch_path(shubra), params: { branch: { associated_warehouse_id: OrganizationAccess::LocationWarehouse::NEW_OPTION } } }
        .not_to change(Warehouse, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(linked(shubra)).to eq([ "Central Store" ])
    end

    it "shows the associated warehouse's name (never its stock) on the location page" do
      get admin_branch_path(shubra)
      expect(page.at_css("[data-testid='location-associated-warehouse']").text).to include("Central Store")
      get admin_branch_path(create(:branch, business: business, name: "Bare"))
      expect(page.at_css("[data-testid='location-associated-warehouse']").text).to include(I18n.t("admin.branches.no_associated_warehouse"))
    end
  end

  describe "edit of a Location that still owns an unlinked legacy warehouse" do
    it "offers no creation and names the warehouse that must be linked first" do
      owned = branch_warehouse_for(shubra, name: "Shubra – المخزن")
      get edit_admin_branch_path(shubra)
      expect(options.map(&:second)).to eq([ "" ])
      expect(page.at_css("[data-testid='location-warehouse-blocked']").text).to include(owned.name)
    end
  end

  it "is closed to a user without manage_branches" do
    viewer = user_with_stock_permissions(business, *inventory_viewer_permissions)
    sign_in viewer
    patch admin_branch_path(shubra), params: { branch: { associated_warehouse_id: spare.id } }
    expect(linked(shubra)).to be_empty
  end
end
