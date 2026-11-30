require "rails_helper"

# Warehouse creation through the warehouse screens (2026-11-27): the owner and
# manage_inventory may create a warehouse; without manage_inventory nobody
# can. Creating one grants nobody access to it — not even its creator — until
# it is selected on a role permission's Selected Warehouses.
RSpec.describe "Inventory::Warehouses — creation authorization", type: :request do
  let(:business) { create(:business) }
  let(:owner)    { create(:user, :owner, business: business) }
  let(:manager)  { user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_inventory) }
  let(:viewer)   { user_with_stock_permissions(business, *inventory_viewer_permissions) }

  def create_warehouse(as:, name: "New Warehouse")
    sign_in as
    post inventory_warehouses_path, params: { warehouse: { name: name, status: "active" } }
  end

  it "lets the owner create a warehouse" do
    expect { create_warehouse(as: owner) }.to change(Warehouse, :count).by(1)
    expect(response).to redirect_to(inventory_warehouse_path(Warehouse.order(:id).last))
  end

  it "lets manage_inventory create a warehouse it then cannot reach until it is selected" do
    manager # their roles select the warehouses that exist now (none)
    viewer
    expect { create_warehouse(as: manager) }.to change(Warehouse, :count).by(1)
    created = Warehouse.order(:id).last

    expect(User.find(manager.id).inventory_warehouse_ids(:view_warehouses, :manage_inventory)).not_to include(created.id)
    expect(User.find(viewer.id).inventory_warehouse_ids(:view_products)).not_to include(created.id)
  end

  it "refuses creation and the new-warehouse page without manage_inventory" do
    expect { create_warehouse(as: viewer) }.not_to change(Warehouse, :count)
    expect(response).to redirect_to(root_path)
    expect(flash[:alert]).to eq(I18n.t("flash.not_authorized"))

    get new_inventory_warehouse_path
    expect(response).to redirect_to(root_path)
  end

  it "shows the Add button only to those who may create" do
    sign_in viewer
    get inventory_warehouses_path
    expect(response.body).not_to include(%(href="#{new_inventory_warehouse_path}"))

    sign_in manager
    get inventory_warehouses_path
    expect(response.body).to include(%(href="#{new_inventory_warehouse_path}"))
  end

  it "lets manage_inventory edit a warehouse inside its scope" do
    warehouse = business.warehouses.create!(name: "Main")
    sign_in user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_inventory)
    patch inventory_warehouse_path(warehouse), params: { warehouse: { name: "Renamed" } }

    expect(response).to redirect_to(inventory_warehouse_path(warehouse))
    expect(warehouse.reload.name).to eq("Renamed")
  end
end
