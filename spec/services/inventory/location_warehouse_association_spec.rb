require "rails_helper"

# Locations redesign — the optional one-to-one Location ↔ Warehouse
# association (docs/architecture/location-warehouse-association.md):
# Inventory::LocationWarehouseAssociation, its contract and the database rules.
RSpec.describe Inventory::LocationWarehouseAssociation do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let(:admin)    { user_with_stock_permissions(business, :manage_branches) } # no inventory permission at all
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:laundry) { create(:branch, business: business, name: "Laundry", branch_type: "laundry") }
  let!(:central) { business.warehouses.create!(name: "Central", kind: "central") }
  let!(:spare)   { business.warehouses.create!(name: "Spare", kind: "central") }

  def associate(branch, warehouse, by: admin) = described_class.new(actor: by).call(branch_id: branch.id, warehouse_id: warehouse&.id)
  def linked(branch) = Warehouse.where(associated_branch_id: branch.id).to_a
  def audits(action) = AuditLog.where(auditable_type: "Warehouse", action: action)

  it "is the registered OrganizationAccess::LocationWarehouse handler" do
    expect(OrganizationAccess::LocationWarehouse.handler).to equal(described_class)
  end

  it "lets a location exist without any warehouse" do
    expect(linked(shubra)).to be_empty
    expect(OrganizationAccess::LocationWarehouse.current_for(branch: shubra)).to be_nil
  end

  it "associates one warehouse, audited fail-closed with the location, and changes nothing else" do
    result = associate(shubra, central)

    expect(result).to be_ok
    expect(central.reload).to have_attributes(associated_branch_id: shubra.id, kind: "central", branch_id: nil)
    expect(OrganizationAccess::LocationWarehouse.current_for(branch: shubra)).to have_attributes(id: central.id, name: "Central")
    entry = audits("associate_location").sole
    expect(entry).to have_attributes(actor_id: admin.id, auditable_id: central.id)
    expect(entry.metadata).to include("location_id" => shubra.id, "location_name" => "Shubra", "location_type" => "sales")
  end

  it "is a no-op (no write, no audit) when the same warehouse is chosen again" do
    associate(shubra, central)
    expect { expect(associate(shubra, central)).to be_ok }.not_to change(AuditLog, :count)
  end

  it "replaces the association: the old warehouse is unlinked first, both audited" do
    associate(shubra, central)
    result = associate(shubra, spare)

    expect(result).to be_ok
    expect(linked(shubra)).to eq([ spare ])
    expect(central.reload.associated_branch_id).to be_nil
    expect(audits("dissociate_location").sole.auditable_id).to eq(central.id)
  end

  it "unlinks with a blank choice" do
    associate(shubra, central)
    expect(described_class.new(actor: admin).call(branch_id: shubra.id, warehouse_id: "")).to be_ok
    expect(linked(shubra)).to be_empty
    expect(audits("dissociate_location").count).to eq(1)
  end

  it "refuses a warehouse already associated with another location (never moves it silently)" do
    associate(shubra, central)
    result = associate(laundry, central)

    expect(result).not_to be_ok
    expect(result.error).to eq(I18n.t("inventory.location_warehouses.errors.warehouse_taken"))
    expect(central.reload.associated_branch_id).to eq(shubra.id)
  end

  it "refuses another business's warehouse or location (forged ids are not found)" do
    foreign_wh     = other.warehouses.create!(name: "Foreign", kind: "central")
    foreign_branch = create(:branch, business: other)

    expect(associate(shubra, foreign_wh).code).to eq(:warehouse_not_found)
    expect(associate(foreign_branch, central).code).to eq(:location_not_found)
    expect(described_class.new(actor: admin).call(branch_id: shubra.id, warehouse_id: "1 OR 1=1").code).to eq(:warehouse_not_found)
    expect(Warehouse.where.not(associated_branch_id: nil)).to be_empty
  end

  it "refuses an inactive warehouse, the transit warehouse, and a warehouse owned by another location" do
    spare.update!(status: "inactive")
    transit = Inventory::TransitWarehouse.for!(business, actor: admin)
    owned   = business.warehouses.create!(name: "Laundry own", kind: "branch", branch: laundry)

    expect(associate(shubra, spare).code).to eq(:warehouse_inactive)
    expect(associate(shubra, transit).code).to eq(:warehouse_not_found)
    expect(associate(shubra, owned).code).to eq(:warehouse_owned_by_other_location)
    expect(associate(laundry, owned)).to be_ok # its own owner
  end

  it "requires manage_branches (association is location management, not an inventory permission)" do
    viewer = user_with_stock_permissions(business, *inventory_viewer_permissions)
    expect(associate(shubra, central, by: viewer).code).to eq(:not_authorized)
    expect(linked(shubra)).to be_empty
  end

  it "rolls back when the audit entry cannot be written" do
    allow_any_instance_of(described_class).to receive(:log_audit!).and_raise(AuditLoggable::AuditWriteFailed)
    expect(associate(shubra, central).code).to eq(:audit_failed)
    expect(central.reload.associated_branch_id).to be_nil
  end

  describe "the options a Location form may offer" do
    it "lists active operational warehouses not associated or owned elsewhere, plus the current one" do
      owned_elsewhere = business.warehouses.create!(name: "Laundry own", kind: "branch", branch: laundry)
      inactive        = business.warehouses.create!(name: "Old", kind: "central", status: "inactive")
      unclassified    = business.warehouses.create!(name: "Legacy")
      Inventory::TransitWarehouse.for!(business, actor: admin)
      other.warehouses.create!(name: "Foreign", kind: "central")
      associate(laundry, spare)

      names = ->(branch) { OrganizationAccess::LocationWarehouse.options_for(branch: branch).map(&:name) }
      expect(names.(shubra)).to eq([ "Central", "Legacy" ])
      expect(names.(laundry)).to eq([ "Central", "Laundry own", "Legacy", "Spare" ])
      expect(names.(business.branches.build)).to eq([ "Central", "Legacy" ])
      expect([ owned_elsewhere, inactive, unclassified ].map(&:id)).to all(be_present)
    end

    it "keeps a current warehouse that was deactivated after it was associated" do
      associate(shubra, spare)
      spare.update!(status: "inactive")
      expect(OrganizationAccess::LocationWarehouse.options_for(branch: shubra).map(&:id)).to include(spare.id)
    end
  end

  describe "the contract's associate!" do
    it "raises Failed with the translated refusal" do
      associate(shubra, central)
      expect { OrganizationAccess::LocationWarehouse.associate!(branch: laundry, option_id: central.id, actor: admin) }
        .to raise_error(OrganizationAccess::LocationWarehouse::Failed, I18n.t("inventory.location_warehouses.errors.warehouse_taken"))
    end
  end

  describe "the deletion blocker" do
    it "names an owned or an associated warehouse, nothing otherwise" do
      expect(OrganizationAccess::LocationWarehouse.blocker_for(branch: shubra)).to be_nil
      associate(shubra, central)
      expect(OrganizationAccess::LocationWarehouse.blocker_for(branch: shubra)).to include("Central")
      business.warehouses.create!(name: "Laundry own", kind: "branch", branch: laundry)
      expect(OrganizationAccess::LocationWarehouse.blocker_for(branch: laundry)).to include("Laundry own")
    end
  end

  describe "association grants no access" do
    let(:central_sales_role) do
      business.permission_roles.create!(name: "Cashier", permissions: %w[view_products view_stock_issues create_stock_issues],
                                        permission_scopes: { "view_products" => "branch_warehouse", "view_stock_issues" => "branch_warehouse",
                                                             "create_stock_issues" => "branch_warehouse" })
    end

    it "a Branch Warehouse scope at the location still reaches only an OWNED warehouse, never the associated one" do
      cashier = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, central_sales_role.id) }
      create(:shift_assignment, user: cashier, branch: shubra)
      associate(shubra, central)

      expect(User.find(cashier.id).inventory_warehouse_ids(:view_products)).to eq([])
    end

    it "Stock Issue attribution still treats an associated central warehouse as central (a beneficiary is required)" do
      associate(shubra, central)
      outcome = Inventory::IssueAttribution.resolve(actor: admin, warehouse: central.reload)
      expect(outcome).not_to be_ok
      expect(outcome.error).to eq(I18n.t("inventory.stock_issues.attribution.errors.beneficiary_required", warehouse: "Central"))
    end
  end

  describe "database rules (each forced past the model)" do
    it "allows one warehouse per location only" do
      central.update_column(:associated_branch_id, shubra.id)
      expect { spare.update_column(:associated_branch_id, shubra.id) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "refuses a location of another business" do
      foreign_branch = create(:branch, business: other)
      expect { central.update_column(:associated_branch_id, foreign_branch.id) }.to raise_error(ActiveRecord::StatementInvalid, /another business/)
    end

    it "refuses associating the transit warehouse" do
      transit = Inventory::TransitWarehouse.for!(business, actor: admin)
      expect { transit.update_column(:associated_branch_id, shubra.id) }.to raise_error(ActiveRecord::StatementInvalid, /warehouses_transit_never_associated/)
    end

    it "refuses associating an owned warehouse with any location but its owner" do
      owned = business.warehouses.create!(name: "Laundry own", kind: "branch", branch: laundry)
      expect { owned.update_column(:associated_branch_id, shubra.id) }.to raise_error(ActiveRecord::StatementInvalid, /warehouses_owned_associated_only_with_owner/)
    end

    it "refuses deleting a location that has an associated warehouse" do
      central.update_column(:associated_branch_id, shubra.id)
      expect { shubra.delete }.to raise_error(ActiveRecord::InvalidForeignKey)
    end

    it "the model reports the same rules as validation errors" do
      central.associated_branch_id = create(:branch, business: other).id
      expect(central).not_to be_valid
      expect(central.errors.of_kind?(:associated_branch, :other_business)).to be(true)
    end
  end

  # 2026-12-03: the only way a warehouse is created.
  describe "creating a new warehouse for the location (NEW_OPTION)" do
    let(:creator) { user_with_stock_permissions(business, :manage_branches, :manage_inventory) }

    def create_new(branch, by: creator, name: nil)
      described_class.new(actor: by).call(branch_id: branch.id, warehouse_id: OrganizationAccess::LocationWarehouse::NEW_OPTION,
                                          new_warehouse_name: name)
    end

    it "creates a central, active, unowned warehouse and associates it, audited create then associate_location" do
      result = create_new(laundry, name: "Wash Store")

      expect(result).to be_ok
      expect(result.warehouse.reload).to have_attributes(name: "Wash Store", kind: "central", branch_id: nil, status: "active",
                                                         associated_branch_id: laundry.id)
      expect(AuditLog.where(auditable_type: "Warehouse", auditable_id: result.warehouse.id).order(:id).pluck(:action))
        .to eq(%w[create associate_location])
    end

    it "replaces the current association; the previous warehouse is only unlinked" do
      associate(shubra, central)
      result = create_new(shubra)

      expect(linked(shubra).map(&:name)).to eq([ "Shubra – المخزن" ])
      expect(result.previous).to eq(central)
      expect(central.reload).to have_attributes(associated_branch_id: nil, kind: "central", status: "active")
      expect(audits("dissociate_location").sole.auditable_id).to eq(central.id)
    end

    it "needs both permissions: manage_branches alone or manage_inventory alone creates nothing" do
      stock_only = user_with_stock_permissions(business, :manage_inventory)
      expect(create_new(laundry, by: admin).code).to eq(:not_authorized)
      expect(create_new(laundry, by: stock_only).code).to eq(:not_authorized)
      expect(Warehouse.count).to eq(2)
      expect(described_class.creatable_by?(actor: admin)).to be(false)
      expect(described_class.creatable_by?(actor: creator)).to be(true)
    end

    it "creates nothing for a location of another business" do
      expect(create_new(create(:branch, business: other)).code).to eq(:location_not_found)
      expect(Warehouse.count).to eq(2)
    end

    it "leaves nothing when the name is taken, and keeps the current association" do
      associate(shubra, central)
      result = create_new(shubra, name: "spare")

      expect(result.code).to eq(:name_taken)
      expect(Warehouse.count).to eq(2)
      expect(linked(shubra)).to eq([ central ])
    end

    it "raises Failed through the contract (the Location's transaction rolls back)" do
      expect do
        OrganizationAccess::LocationWarehouse.associate!(branch: laundry, option_id: OrganizationAccess::LocationWarehouse::NEW_OPTION,
                                                         actor: admin)
      end.to raise_error(OrganizationAccess::LocationWarehouse::Failed)
    end
  end
end
