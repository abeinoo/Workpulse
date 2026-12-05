require "rails_helper"

# Warehouses are created ONLY from a Location's Create / Edit page
# (2026-12-03): the Warehouses page has no Add button and no new / create
# route; the Location form's "Create a new warehouse" creates a CENTRAL
# warehouse through Inventory::LocationWarehouseAssociation#create_for, which
# inserts it already associated with the location (WarehouseManager only
# builds it). A Location that has a warehouse never gets another (R-e).
# Creating it grants nobody access.
RSpec.describe "Warehouse creation — only from a Location", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let(:owner)    { create(:user, :owner, business: business) }
  # Both halves of the operation: the location (manage_branches) and warehouse creation (manage_inventory).
  let(:creator)        { user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_inventory, :manage_branches) }
  let(:location_admin) { user_with_stock_permissions(business, :manage_branches) }
  let(:stock_manager)  { user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_inventory) }
  let(:viewer)         { user_with_stock_permissions(business, *inventory_viewer_permissions) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:central) { business.warehouses.create!(name: "Central", kind: "central") }

  def warehouse_audits = AuditLog.where(auditable_type: "Warehouse")
  def new_option = OrganizationAccess::LocationWarehouse::NEW_OPTION
  def page = Nokogiri::HTML(response.body)
  def option_values = page.css("select#branch_associated_warehouse_id option").map { _1["value"] }

  def location_params(name: "Wash", type: "laundry", **extra)
    { branch: { name: name, branch_type: type, address: "Street 1" }.merge(extra) }
  end

  describe "the Warehouses page offers no independent creation" do
    it "has no new / create route" do
      expect { Rails.application.routes.recognize_path("/inventory/warehouses", method: :post) }
        .to raise_error(ActionController::RoutingError)
      expect(Rails.application.routes.url_helpers).not_to respond_to(:new_inventory_warehouse_path)
      expect(Inventory::WarehousesController.action_methods).not_to include("new", "create")
    end

    it "creates nothing on a direct POST, whoever sends it" do
      sign_in owner
      expect { post "/inventory/warehouses", params: { warehouse: { name: "Riyadh Central", status: "active" } } }
        .not_to change(Warehouse, :count)
      expect(response).to have_http_status(:not_found)
      expect(warehouse_audits).to be_empty
    end

    it "does not open a new-warehouse form (the path is just an unknown warehouse)" do
      sign_in owner
      get "/inventory/warehouses/new"
      expect(response).to have_http_status(:not_found)
    end

    it "shows no Add button, and tells those who may create where to do it" do
      sign_in creator
      get inventory_warehouses_path
      expect(response.body).not_to include("/inventory/warehouses/new")
      expect(response.body).not_to include("Add Warehouse")
      hint = page.at_css("[data-testid='warehouse-creation-hint']")
      expect(hint.text).to include(I18n.t("inventory.warehouses.created_from_location_hint"))
      expect(hint.at_css("a")["href"]).to eq(admin_branches_path)

      sign_in viewer
      get inventory_warehouses_path
      expect(page.at_css("[data-testid='warehouse-creation-hint']")).to be_nil
    end

    it "still edits and keeps every existing warehouse" do
      sign_in stock_manager
      patch inventory_warehouse_path(central), params: { warehouse: { name: "Renamed" } }
      expect(central.reload.name).to eq("Renamed")
    end
  end

  describe "creating from the Location Create page" do
    it "creates the location with a new central warehouse associated with it, both audited" do
      sign_in creator
      expect { post admin_branches_path, params: location_params(associated_warehouse_id: new_option, new_warehouse_name: "Wash Store") }
        .to change(Branch, :count).by(1).and change(Warehouse, :count).by(1)

      location  = Branch.order(:id).last
      warehouse = Warehouse.order(:id).last
      expect(response).to redirect_to(admin_branch_path(location))
      expect(warehouse).to have_attributes(name: "Wash Store", kind: "central", branch_id: nil, status: "active",
                                           business_id: business.id, associated_branch_id: location.id)

      create_entry, associate_entry = warehouse_audits.where(auditable_id: warehouse.id).order(:id).to_a
      expect(create_entry).to have_attributes(action: "create", actor_id: creator.id)
      expect(create_entry.metadata).to include("source" => "location", "location_id" => location.id, "kind" => "central")
      expect(associate_entry).to have_attributes(action: "associate_location", actor_id: creator.id)
    end

    it "names it \"<Location name> – المخزن\" when no name is given" do
      sign_in creator
      post admin_branches_path, params: location_params(name: "Nasr", type: "sales", associated_warehouse_id: new_option, new_warehouse_name: " ")
      expect(Warehouse.order(:id).last).to have_attributes(name: "Nasr – المخزن", associated_branch_id: Branch.order(:id).last.id)
    end

    it "creates neither when the warehouse is refused (a taken name), and keeps the choice on the form" do
      sign_in creator
      expect { post admin_branches_path, params: location_params(associated_warehouse_id: new_option, new_warehouse_name: "central") }
        .not_to change { [ Branch.count, Warehouse.count, warehouse_audits.count ] }
      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css("select#branch_associated_warehouse_id option[selected]")["value"]).to eq(new_option)
      expect(page.at_css("#branch_new_warehouse_name")["value"]).to eq("central")
      expect(page.at_css("[data-testid='location-new-warehouse']")["hidden"]).to be_nil
    end

    it "creates neither when the audit entry cannot be written" do
      fail_audit_writes!(:create)
      sign_in creator
      expect { post admin_branches_path, params: location_params(associated_warehouse_id: new_option) }
        .not_to change { [ Branch.count, Warehouse.count ] }
      expect(CGI.unescapeHTML(response.body)).to include(I18n.t("inventory.location_warehouses.errors.audit_failed"))
    end

    it "never creates a warehouse unless asked" do
      sign_in creator
      expect { post admin_branches_path, params: location_params }.not_to change(Warehouse, :count)
      expect { post admin_branches_path, params: location_params(name: "Bare", associated_warehouse_id: "") }.not_to change(Warehouse, :count)
    end

    it "ignores a forged kind, owner, business or status — always central, active, unowned, this business" do
      sign_in creator
      post admin_branches_path, params: location_params(associated_warehouse_id: new_option, kind: "branch", branch_id: shubra.id,
                                                        business_id: other.id, status: "inactive")
      expect(Warehouse.order(:id).last).to have_attributes(kind: "central", branch_id: nil, business_id: business.id, status: "active")
      expect(other.warehouses).to be_empty
    end
  end

  describe "creating from the Location Edit page" do
    it "creates one for a Location that has none" do
      sign_in creator
      expect { patch admin_branch_path(shubra), params: { branch: { name: "Shubra", associated_warehouse_id: new_option } } }
        .to change(Warehouse, :count).by(1)
      expect(Warehouse.where(associated_branch_id: shubra.id).pluck(:name)).to eq([ "Shubra – المخزن" ])
    end

    it "never replaces an existing association: refused, nothing created, the old link kept" do
      Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: shubra.id, warehouse_id: central.id)
      sign_in creator

      expect { patch admin_branch_path(shubra), params: { branch: { name: "Renamed", associated_warehouse_id: new_option } } }
        .not_to change(Warehouse, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(shubra.reload.name).to eq("Shubra")
      expect(central.reload.associated_branch_id).to eq(shubra.id)
    end

    it "refuses while the Location owns an unlinked legacy warehouse (it must be linked first)" do
      owned = branch_warehouse_for(shubra, name: "Shubra Legacy")
      sign_in creator

      expect { patch admin_branch_path(shubra), params: { branch: { associated_warehouse_id: new_option } } }
        .not_to change(Warehouse, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(CGI.unescapeHTML(response.body)).to include("Shubra Legacy")
      expect(owned.reload.associated_branch_id).to be_nil
    end

    it "offers the option, hidden name field included, only to those who may create warehouses" do
      sign_in creator
      get edit_admin_branch_path(shubra)
      expect(option_values).to include(new_option)
      expect(page.at_css("[data-testid='location-new-warehouse']")["hidden"]).not_to be_nil

      sign_in location_admin
      get edit_admin_branch_path(shubra)
      expect(response).to have_http_status(:ok)
      expect(option_values).not_to include(new_option)
      expect(page.at_css("#branch_new_warehouse_name")).to be_nil
    end
  end

  describe "authorization — both permissions, re-checked by the service" do
    it "refuses a location manager without a warehouse-management permission — nothing is saved" do
      sign_in location_admin
      expect { patch admin_branch_path(shubra), params: { branch: { name: "Renamed", associated_warehouse_id: new_option } } }
        .not_to change(Warehouse, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(shubra.reload.name).to eq("Shubra")
      expect(CGI.unescapeHTML(response.body)).to include(I18n.t("inventory.warehouses.errors.not_authorized"))
    end

    it "refuses a stock manager without manage_branches" do
      sign_in stock_manager
      expect { post admin_branches_path, params: location_params(associated_warehouse_id: new_option) }.not_to change(Warehouse, :count)
      expect(response).to redirect_to(root_path)
    end
  end

  describe "access is never granted by creating or associating" do
    it "gives nobody — not the creator, not a branch-scoped user of that location — access to the new warehouse" do
      role = business.permission_roles.create!(name: "Cashier", permissions: %w[view_products view_stock_issues],
                                               permission_scopes: { "view_products" => "branch_warehouse", "view_stock_issues" => "branch_warehouse" })
      branch_scoped = create(:user, business: business).tap do |u|
        u.update_column(:permission_role_id, role.id)
        create(:shift_assignment, user: u, branch: shubra)
      end
      sign_in creator
      patch admin_branch_path(shubra), params: { branch: { name: "Shubra", associated_warehouse_id: new_option } }
      created = Warehouse.find_by!(associated_branch_id: shubra.id)

      expect(User.find(creator.id).inventory_warehouse_ids(:view_warehouses, :manage_inventory)).not_to include(created.id)
      expect(User.find(branch_scoped.id).inventory_warehouse_ids(:view_products)).not_to include(created.id)
      expect(Warehouse.where(business_id: business.id, branch_id: shubra.id)).to be_empty # never owned
    end
  end

  describe "existing warehouses are untouched" do
    it "leaves every other warehouse row, its kind and its owner exactly as it was" do
      legacy  = business.warehouses.create!(name: "المخزن الرئيسي") # unclassified, like production #1
      owned   = branch_warehouse_for(shubra, name: "Shubra – المخزن")
      transit = Inventory::TransitWarehouse.for!(business, actor: owner)
      before  = Warehouse.where(id: [ central.id, legacy.id, owned.id, transit.id ]).order(:id).map(&:attributes)

      sign_in creator
      post admin_branches_path, params: location_params(associated_warehouse_id: new_option)

      expect(Warehouse.where(id: [ central.id, legacy.id, owned.id, transit.id ]).order(:id).map(&:attributes)).to eq(before)
    end
  end
end
