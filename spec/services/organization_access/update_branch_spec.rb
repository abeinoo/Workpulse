require "rails_helper"

# Locations redesign (2026-12-03): an update never creates, deletes or
# re-associates a warehouse (any type change included); a rename ALWAYS
# renames a warehouse the location OWNS (legacy kind "branch"), never one it is
# only associated with.
RSpec.describe OrganizationAccess::UpdateBranch do
  let(:business) { create(:business) }
  let(:admin)    { user_with_stock_permissions(business, :manage_branches) }
  let(:product)  { business.products.create!(name: "Shampoo", sku: "SH-#{SecureRandom.hex(2)}", average_cost_price: 5) }

  def update(branch, actor: admin, rows: nil, **attributes)
    described_class.new(branch.id, actor: actor, attributes: attributes.transform_keys(&:to_s), terminal_rows: rows).call
  end

  def warehouse_audits = AuditLog.where(auditable_type: "Warehouse", action: "create")

  describe "a type change" do
    let(:laundry) { create(:branch, business: business, name: "Wash", branch_type: "laundry") }

    it "never creates a warehouse (non-Sales -> Sales, or any other type)" do
      expect(update(laundry, branch_type: "sales")).to be_ok
      expect(update(laundry, branch_type: "headquarters", name: "Wash 2")).to be_ok
      expect(Warehouse.count).to eq(0)
      expect(warehouse_audits).to be_empty
    end

    it "never touches an associated warehouse (no re-association, no rename)" do
      central = business.warehouses.create!(name: "Central", kind: "central")
      Inventory::LocationWarehouseAssociation.new(actor: admin).call(branch_id: laundry.id, warehouse_id: central.id)

      expect(update(laundry, branch_type: "sales", name: "Shop")).to be_ok
      expect(central.reload).to have_attributes(associated_branch_id: laundry.id, name: "Central", kind: "central")
    end
  end

  describe "sales -> non-sales" do
    let(:sales) { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
    let!(:warehouse) { branch_warehouse_for(sales, name: "Nasr – المخزن") } # an owned (legacy) warehouse

    it "keeps the warehouse, its stock and its movements exactly as they were" do
      InventoryMovement.create!(business: business, product: product, warehouse: warehouse, direction: :in,
                                reason: :opening_balance, quantity: 7, unit_cost: 5, occurred_on: Date.new(2026, 1, 1))
      before = InventoryMovement.where(warehouse_id: warehouse.id).pluck(:id, :quantity, :direction, :reason)

      expect { expect(update(sales, branch_type: "laundry")).to be_ok }.not_to change(AuditLog.where(auditable_type: "Warehouse"), :count)

      expect(warehouse.reload).to have_attributes(kind: "branch", branch_id: sales.id, name: "Nasr – المخزن", status: "active")
      expect(InventoryMovement.where(warehouse_id: warehouse.id).pluck(:id, :quantity, :direction, :reason)).to eq(before)
      expect(product.stock_in(warehouse)).to eq(7)
    end
  end

  describe "any update of a location without a warehouse" do
    it "never creates one, active or inactive" do
      hq     = create(:branch, business: business, name: "HQ", branch_type: "headquarters")
      closed = create(:branch, business: business, branch_type: "sales").tap { |b| b.update_column(:active, false) }

      expect(update(hq, address: "New address")).to be_ok
      expect(update(closed, name: "Closed renamed")).to be_ok
      expect(Warehouse.count).to eq(0)
    end
  end

  describe "a rename" do
    let(:laundry) { create(:branch, business: business, name: "Wash", branch_type: "laundry") }

    before { branch_warehouse_for(laundry, name: "Wash – المخزن") } # an owned (legacy) warehouse

    it "always renames the branch warehouse in the same change, audited" do
      warehouse = Warehouse.find_by!(branch_id: laundry.id)

      expect(update(laundry, name: "Wash Renamed")).to be_ok
      expect(warehouse.reload.name).to eq("Wash Renamed – المخزن")
      audit = AuditLog.where(auditable: warehouse, action: "rename").sole
      expect(audit).to have_attributes(actor_id: admin.id)
      expect(audit.diff).to eq(name: [ "Wash – المخزن", "Wash Renamed – المخزن" ])
    end

    it "renames the warehouse of an inactive branch too" do
      warehouse = Warehouse.find_by!(branch_id: laundry.id)
      laundry.update_column(:active, false)

      expect(update(laundry, name: "Old Wash")).to be_ok
      expect(warehouse.reload.name).to eq("Old Wash – المخزن")
    end

    it "rolls the whole update back when the new warehouse name is taken" do
      business.warehouses.create!(name: "Taken – المخزن", kind: "central")

      result = update(laundry, name: "Taken", address: "Changed")

      expect(result).not_to be_ok
      expect(result.error).to eq(:warehouse_rename_failed)
      expect(laundry.reload).to have_attributes(name: "Wash")
      expect(Warehouse.find_by!(branch_id: laundry.id).name).to eq("Wash – المخزن")
    end
  end

  it "refuses an unknown branch type as a form error and changes nothing" do
    laundry = create(:branch, business: business, branch_type: "laundry")
    result = update(laundry, branch_type: "casino")

    expect(result.record.errors.of_kind?(:branch_type, :inclusion)).to be(true)
    expect(laundry.reload).to be_branch_type_laundry
    expect(Warehouse.count).to eq(0)
  end

  it "refuses an actor without manage_branches" do
    laundry = create(:branch, business: business, branch_type: "laundry")
    result = update(laundry, actor: user_with_stock_permissions(business, *inventory_viewer_permissions), branch_type: "sales")

    expect(result.error).to eq(:not_authorized)
    expect(laundry.reload).to be_branch_type_laundry
    expect(Warehouse.count).to eq(0)
  end

  it "cannot reach another business's branch" do
    foreign = create(:branch, branch_type: "laundry")

    expect { update(foreign, branch_type: "sales") }.to raise_error(ActiveRecord::RecordNotFound)
    expect(foreign.reload).to be_branch_type_laundry
  end
end
