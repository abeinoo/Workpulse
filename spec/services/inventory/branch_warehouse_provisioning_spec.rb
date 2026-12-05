require "rails_helper"

# Locations redesign (2026-12-03): what remains of Inventory::BranchWarehouseProvisioning,
# the OrganizationAccess::BranchProvisioning implementation — the warehouse a
# location OWNS (legacy kind "branch") follows the location's name. A location
# never provisions, nor deletes, a warehouse any more.
RSpec.describe Inventory::BranchWarehouseProvisioning do
  let(:business) { create(:business) }
  let(:actor)    { user_with_stock_permissions(business, :manage_branches) } # no inventory permission at all
  let(:branch)   { create(:branch, business: business, name: "Shubra", branch_type: "sales") }

  # An owned warehouse as the retired provisioning / a classification left it.
  def provision = branch_warehouse_for(branch, name: "#{branch.name} – المخزن")

  it "is the registered OrganizationAccess::BranchProvisioning handler, and the contract only renames" do
    expect(OrganizationAccess::BranchProvisioning.handler).to equal(described_class)
    expect(OrganizationAccess::BranchProvisioning::OPERATIONS).to eq(%i[rename!])
    expect(described_class).not_to respond_to(:provision!)
    expect(described_class).not_to respond_to(:release!)
    expect(Inventory::WarehouseManager.new(actor: actor)).not_to respond_to(:provision_branch_warehouse)
    expect(Inventory::WarehouseManager.new(actor: actor)).not_to respond_to(:release_branch_warehouse)
  end

  describe "rename!" do
    def rename(target = branch) = Branch.transaction { described_class.rename!(branch: target, actor: actor) }

    it "gives the branch warehouse the branch's new name, audited" do
      warehouse = provision
      branch.update!(name: "Shubra North")

      expect(rename).to eq(warehouse)
      expect(warehouse.reload.name).to eq("Shubra North – المخزن")
      audit = AuditLog.where(auditable: warehouse, action: "rename").sole
      expect(audit).to have_attributes(actor_id: actor.id)
      expect(audit.diff).to eq(name: [ "Shubra – المخزن", "Shubra North – المخزن" ])
      expect(audit.metadata).to include("source" => "branch_rename")
    end

    it "always renames — even a warehouse whose name was changed by hand" do
      warehouse = provision
      warehouse.update!(name: "Hand-picked name")
      branch.update!(name: "Renamed")

      rename
      expect(warehouse.reload.name).to eq("Renamed – المخزن")
    end

    it "writes nothing when the name already matches, or when the branch has no warehouse" do
      provision
      expect { rename }.not_to change(AuditLog, :count)

      bare = create(:branch, business: business, name: "Bare")
      expect(rename(bare)).to be_nil
      expect(Warehouse.where(branch_id: bare.id)).to be_empty
    end

    it "fails clearly when the new name is taken, and changes nothing" do
      warehouse = provision
      business.warehouses.create!(name: "Taken – المخزن", kind: "central")
      branch.update!(name: "Taken")

      expect { rename }.to raise_error(OrganizationAccess::BranchProvisioning::Failed,
                                       I18n.t("inventory.warehouses.errors.name_taken", name: "Taken – المخزن"))
      expect(warehouse.reload.name).to eq("Shubra – المخزن")
    end
  end


  it "never renames a warehouse the location is only ASSOCIATED with" do
    central = business.warehouses.create!(name: "Central", kind: "central")
    Inventory::LocationWarehouseAssociation.new(actor: actor).call(branch_id: branch.id, warehouse_id: central.id)
    branch.update!(name: "Renamed")

    expect(Branch.transaction { described_class.rename!(branch: branch, actor: actor) }).to be_nil
    expect(central.reload.name).to eq("Central")
  end
end
