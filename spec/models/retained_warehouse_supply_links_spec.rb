require "rails_helper"

# Warehouse → branch supply links were retired on 2026-12-02: no model, route,
# screen or report uses them. Their table is kept, untouched, as history until
# a separately approved archival — so the existing rows must never be deleted
# or cascaded by the application, and still protect what they reference.
RSpec.describe "Retained warehouse_branch_supplies history" do
  let(:business)  { create(:business) }
  let!(:owner)    { create(:user, :owner, business: business) }
  let!(:branch)   { create(:branch, business: business, name: "Linked") }
  let!(:other)    { create(:branch, business: business, name: "Main") }
  let(:warehouse) { business.warehouses.create!(name: "Central", kind: "central") }
  let(:conn)      { ActiveRecord::Base.connection }

  before do
    conn.execute("INSERT INTO warehouse_branch_supplies (business_id, warehouse_id, branch_id, active, created_at, updated_at) " \
                 "VALUES (#{Integer(business.id)}, #{Integer(warehouse.id)}, #{Integer(branch.id)}, true, now(), now())")
  end

  def rows = conn.select_value("SELECT COUNT(*) FROM warehouse_branch_supplies").to_i

  it "has no application model, route or service any more" do
    expect(defined?(WarehouseBranchSupply)).to be_nil
    expect(defined?(Inventory::BranchSupplyMap)).to be_nil
    expect(defined?(Inventory::WarehouseSupplyAssigner)).to be_nil
    expect(Rails.application.routes.url_helpers).not_to respond_to(:inventory_warehouse_supplies_path)
  end

  it "keeps the table and its rows" do
    expect(conn.table_exists?(:warehouse_branch_supplies)).to be(true)
    expect(rows).to eq(1)
  end

  it "refuses to delete a branch a retained row references, and deletes nothing" do
    result = OrganizationAccess::DeleteBranch.new(branch.id, actor: owner, reason: "Closing").call

    expect(result.error).to eq(:has_history)
    expect(Branch.exists?(branch.id)).to be(true)
    expect(rows).to eq(1)
  end

  it "keeps a warehouse a retained row references from being deleted" do
    expect(Inventory::WarehouseManager.new(actor: owner).blockers_for(warehouse.id)).to include(:warehouse_branch_supplies)
  end
end
