require "rails_helper"

# Locations redesign (2026-12-03): creating a location of ANY type never
# creates a warehouse unless asked; the form may create a NEW one for it in the
# same transaction — never select an existing one (R-e,
# OrganizationAccess::LocationWarehouse). Association grants
# nobody access (the branch_warehouse scope resolves only an owned warehouse).
RSpec.describe OrganizationAccess::CreateBranch do
  let(:business)    { create(:business) }
  let(:other)       { create(:business) }
  let(:admin)       { user_with_stock_permissions(business, :manage_branches) }
  let(:no_rights)   { user_with_stock_permissions(business, *inventory_viewer_permissions) }

  def create_branch(name: "Shubra", type: "sales", actor: admin, rows: nil)
    described_class.new(actor: actor, attributes: { "name" => name, "address" => "St 1", "branch_type" => type },
                        terminal_rows: rows).call
  end

  def warehouse_audits = AuditLog.where(auditable_type: "Warehouse", action: "create")

  # Every type, including Sales: no warehouse is ever created for a location.
  Branch.branch_types.each_key do |type|
    it "creates a #{type} location with no warehouse and no warehouse audit entry" do
      result = nil
      expect { result = create_branch(name: "Unit", type: type) }.not_to change(Warehouse, :count)

      expect(result).to be_ok
      expect(result.record).to be_persisted
      expect(Warehouse.where(branch_id: result.record.id).or(Warehouse.where(associated_branch_id: result.record.id))).to be_empty
      expect(warehouse_audits).to be_empty
    end
  end

  it "keeps its POS terminals in the same change" do
    result = create_branch(rows: [ { "terminal_id" => "T-100", "label" => "Front", "active" => "1" } ])

    expect(result).to be_ok
    expect(result.record.pos_terminals.pluck(:terminal_id)).to eq([ "T-100" ])
  end

  it "never touches an existing warehouse carrying the old conventional name" do
    central = business.warehouses.create!(name: "Shubra – المخزن", kind: "central")

    expect(create_branch).to be_ok
    expect(central.reload).to have_attributes(kind: "central", branch_id: nil, associated_branch_id: nil, name: "Shubra – المخزن")
  end

  it "creates a new warehouse for it in the same change, already associated" do
    creator = user_with_stock_permissions(business, :manage_branches, :manage_inventory)
    result = described_class.new(actor: creator, attributes: { "name" => "Wash", "address" => "x", "branch_type" => "laundry" },
                                 warehouse_option_id: OrganizationAccess::LocationWarehouse::NEW_OPTION).call

    expect(result).to be_ok
    warehouse = Warehouse.find_by!(associated_branch_id: result.record.id)
    expect(warehouse).to have_attributes(kind: "central", branch_id: nil, name: "Wash – المخزن") # association is not ownership
  end

  it "is not created when an existing warehouse is chosen — the location, its terminals and nothing else roll back" do
    central  = business.warehouses.create!(name: "Central", kind: "central")
    taken_by = create(:branch, business: business)
    Inventory::LocationWarehouseAssociation.new(actor: admin).call(branch_id: taken_by.id, warehouse_id: central.id)
    spare = business.warehouses.create!(name: "Spare", kind: "central")

    [ central, spare ].each do |warehouse|
      result = nil
      expect {
        result = described_class.new(actor: admin, attributes: { "name" => "Wash", "address" => "x", "branch_type" => "laundry" },
                                     terminal_rows: [ { "terminal_id" => "T-200", "label" => "Front", "active" => "1" } ],
                                     warehouse_option_id: warehouse.id.to_s).call
      }.not_to change { [ Branch.count, PosTerminal.count, AuditLog.count ] }
      expect(result.error).to eq(:invalid)
      expect(result.record).to be_new_record
      expect(result.record.errors[:base].sole).to eq(I18n.t("inventory.location_warehouses.errors.association_immutable"))
    end
    expect([ central.reload.associated_branch_id, spare.reload.associated_branch_id ]).to eq([ taken_by.id, nil ])
  end

  it "grants nobody access through its new warehouse: a branch_warehouse scope resolves only an owned one" do
    creator = user_with_stock_permissions(business, :manage_branches, :manage_inventory)
    result = described_class.new(actor: creator, attributes: { "name" => "Shop", "address" => "x", "branch_type" => "sales" },
                                 warehouse_option_id: OrganizationAccess::LocationWarehouse::NEW_OPTION).call
    created = Warehouse.find_by!(associated_branch_id: result.record.id)

    expect(Inventory::WarehouseAccess.scoped_warehouse_ids_for(creator, permission: "view_stock_issues", scope: "branch_warehouse"))
      .not_to include(created.id)
    expect(admin.inventory_warehouse_ids("view_stock_issues")).to eq([])
  end

  it "refuses an unknown branch type as a form error, creating nothing" do
    result = create_branch(type: "casino")

    expect(result).not_to be_ok
    expect(result.record.errors.of_kind?(:branch_type, :inclusion)).to be(true)
    expect([ Branch.count, Warehouse.count ]).to eq([ 0, 0 ])
  end

  it "reports model validation errors and creates nothing" do
    result = create_branch(name: "")

    expect(result.error).to eq(:invalid)
    expect(result.record.errors.of_kind?(:name, :blank)).to be(true)
    expect([ Branch.count, Warehouse.count ]).to eq([ 0, 0 ])
  end

  it "refuses an actor without manage_branches" do
    result = create_branch(actor: no_rights)

    expect(result.error).to eq(:not_authorized)
    expect([ Branch.count, Warehouse.count ]).to eq([ 0, 0 ])
  end

  it "creates the branch in the actor's own business only" do
    other_admin = user_with_stock_permissions(other, :manage_branches)
    branch = create_branch(actor: other_admin).record

    expect(branch.business_id).to eq(other.id)
  end
end
