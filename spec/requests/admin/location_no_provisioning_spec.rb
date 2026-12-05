require "rails_helper"

# Locations redesign (2026-12-03) through the Location screens: creating a
# location, or changing its type, never creates a warehouse; deleting one never
# deletes a warehouse — a location that owns one or has one associated is
# refused with the exact blocker.
RSpec.describe "Admin locations — no warehouse provisioning", type: :request do
  let(:business) { create(:business) }
  let(:admin)    { api_user_with(business, :manage_branches) }

  before { sign_in admin }

  it "creates a location of every type without a warehouse" do
    Branch.branch_types.each_key do |type|
      expect {
        post admin_branches_path, params: { branch: { name: "Site #{type}", address: "St 1", branch_type: type } }
      }.to change(Branch, :count).by(1).and change(Warehouse, :count).by(0)
    end
  end

  it "changes a location's type without creating, deleting or re-associating a warehouse" do
    laundry = create(:branch, business: business, name: "Wash", branch_type: "laundry")
    patch admin_branch_path(laundry), params: { branch: { branch_type: "sales" } }

    expect(response).to redirect_to(admin_branch_path(laundry))
    expect(laundry.reload).to be_branch_type_sales
    expect(Warehouse.count).to eq(0)
  end

  describe "DELETE" do
    let!(:branch)  { create(:branch, business: business, name: "Spare", branch_type: "other") }
    let!(:main)    { create(:branch, business: business, name: "Main", branch_type: "sales") } # not the last active one
    let!(:central) { business.warehouses.create!(name: "Central", kind: "central") }

    it "refuses a location with an associated warehouse, naming it, and deletes nothing" do
      Inventory::LocationWarehouseAssociation.new(actor: admin).call(branch_id: branch.id, warehouse_id: central.id)
      delete admin_branch_path(branch), params: { reason: "Created by mistake" }

      expect(response).to redirect_to(admin_branch_path(branch))
      expect(flash[:alert]).to include("Central")
      expect(flash[:alert]).to start_with(I18n.t("admin.branches.lifecycle.errors.warehouse_blocks_deletion", reason: "").strip)
      expect([ Branch.exists?(branch.id), Warehouse.exists?(central.id) ]).to eq([ true, true ])
    end

    it "offers no way to remove the association to make deletion possible (R-e)" do
      Inventory::LocationWarehouseAssociation.new(actor: admin).call(branch_id: branch.id, warehouse_id: central.id)
      patch admin_branch_path(branch), params: { branch: { associated_warehouse_id: "" } }
      delete admin_branch_path(branch), params: { reason: "Created by mistake" }

      expect(flash[:alert]).to include("Central")
      expect(Branch.exists?(branch.id)).to be(true)
      expect(Warehouse.find(central.id).associated_branch_id).to eq(branch.id)
    end

    it "deletes a location without any warehouse" do
      delete admin_branch_path(branch), params: { reason: "Created by mistake" }
      expect(flash[:notice]).to eq(I18n.t("flash.branch_deleted"))
      expect([ Branch.exists?(branch.id), Warehouse.exists?(central.id) ]).to eq([ false, true ])
    end

    it "refuses a location that owns a warehouse (legacy), even an empty one, and never deletes the warehouse" do
      owned = branch_warehouse_for(branch, name: "Spare – المخزن")
      delete admin_branch_path(branch), params: { reason: "Created by mistake" }

      expect(flash[:alert]).to include("Spare – المخزن")
      expect([ Branch.exists?(branch.id), Warehouse.exists?(owned.id) ]).to eq([ true, true ])
    end
  end
end
