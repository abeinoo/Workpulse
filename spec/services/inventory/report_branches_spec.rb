require "rails_helper"

# Inventory::ReportBranches — the branches a report's branch filter offers:
# owners of the warehouses in scope (Warehouse.branch_id) plus branches the
# ledger attributes consumption to inside them. No supply links.
RSpec.describe Inventory::ReportBranches do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let(:owner_a)  { business.branches.create!(name: "A", active: true) }
  let(:owner_b)  { business.branches.create!(name: "B", active: true) }
  let(:beneficiary) { business.branches.create!(name: "Beneficiary", active: true) }
  let!(:idle)    { business.branches.create!(name: "Idle", active: true) } # owns nothing, consumed nothing
  let!(:wh_a)    { business.warehouses.create!(name: "A store", kind: "branch", branch: owner_a) }
  let!(:wh_b)    { business.warehouses.create!(name: "B store", kind: "branch", branch: owner_b) }
  let!(:central) { business.warehouses.create!(name: "Central", kind: "central") }
  let(:product)  { business.products.create!(name: "Soap", sku: "S-1", initial_cost_price: 1, average_cost_price: 1) }

  before do
    InventoryMovement.create!(business: business, product: product, warehouse: central, branch: beneficiary,
                              direction: "out", reason: "stock_issue", quantity: 1, unit_cost: 1, occurred_on: Date.current)
    foreign = other.branches.create!(name: "Foreign", active: true)
    other.warehouses.create!(name: "Foreign store", kind: "branch", branch: foreign)
  end

  def branches(ids) = described_class.new(business, warehouse_ids: ids).branches.map(&:name)

  it "offers every owner and every attributed branch to an unrestricted viewer — never another business's" do
    expect(branches(nil)).to eq(%w[A B Beneficiary])
  end

  it "a branch-warehouse scope offers only that warehouse's owner" do
    expect(branches([ wh_a.id ])).to eq(%w[A])
  end

  it "a central-warehouse scope offers the branches its consumption is attributed to, and no owner" do
    expect(branches([ central.id ])).to eq(%w[Beneficiary])
  end

  it "an empty scope offers nothing" do
    expect(branches([])).to eq([])
  end

  it "maps each owner to its warehouse within the scope only" do
    expect(described_class.new(business, warehouse_ids: [ wh_b.id ]).owned_warehouse_ids).to eq(owner_b.id => wh_b.id)
  end
end
