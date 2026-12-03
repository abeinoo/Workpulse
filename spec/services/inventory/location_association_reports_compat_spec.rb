require "rails_helper"

# Locations redesign — compatibility (PR F): associating warehouses with
# locations changes NO report, attribution or access figure. Ownership
# (kind "branch" + branch_id) and the ledger's recorded attribution stay the
# only inputs of Branch Comparison, the report branch filter, Stock Issue
# attribution, the Finance profitability rows / non-Sales line and warehouse
# access. Every figure is computed before and after a set of associations and
# must be identical.
RSpec.describe "Location warehouse association — reports, finance and access are unchanged" do
  let(:business) { create(:business) }
  let(:owner)    { create(:user, :owner, business: business) }
  let!(:sales)   { create(:branch, business: business, name: "Sales A", branch_type: "sales") }
  let!(:sales_b) { create(:branch, business: business, name: "Sales B", branch_type: "sales") }
  let!(:laundry) { create(:branch, business: business, name: "Laundry", branch_type: "laundry") }
  let!(:hq)      { create(:branch, business: business, name: "HQ", branch_type: "headquarters") }
  let!(:owned)   { branch_warehouse_for(sales, name: "Sales A – المخزن") }
  let!(:central) { business.warehouses.create!(name: "Central", kind: "central") }
  let!(:spare)   { business.warehouses.create!(name: "Spare", kind: "central") }
  let!(:legacy)  { business.warehouses.create!(name: "Legacy") } # unclassified
  let!(:product) { business.products.create!(name: "Soap", sku: "SOAP-1", initial_cost_price: 10, average_cost_price: 10) }
  let(:today)    { Date.current }

  def move(warehouse, branch, direction, quantity, reason)
    business.inventory_movements.create!(product: product, warehouse: warehouse, branch: branch, direction: direction,
                                         reason: reason, quantity: quantity, unit_cost: 10, occurred_on: today)
  end

  before do
    [ owned, central, spare, legacy ].each { |w| move(w, nil, "in", 100, "opening_balance") }
    move(owned, sales, "out", 7, "stock_issue")     # owner attribution
    move(central, sales_b, "out", 5, "stock_issue") # beneficiary from central
    move(central, laundry, "out", 4, "stock_issue") # non-Sales beneficiary
    move(spare, hq, "out", 3, "stock_issue")
    move(legacy, nil, "out", 2, "stock_issue")      # unallocated
  end

  def cashier
    role = business.permission_roles.create!(name: "Cashier", permissions: %w[view_products view_stock_issues],
                                             permission_scopes: { "view_products" => "branch_warehouse", "view_stock_issues" => "branch_warehouse" })
    create(:user, business: business).tap do |u|
      u.update_column(:permission_role_id, role.id)
      create(:shift_assignment, user: u, branch: sales_b)
    end
  end

  def snapshot(viewer)
    comparison = Inventory::Reports::BranchComparison.new(business, product_id: product.id, from: today - 1, to: today)
    profit     = Finance::Reports::BranchProfitability.new(business, year: today.year, month: today.month).call
    {
      report_branches:   Inventory::ReportBranches.new(business).branch_ids.sort,
      owned_warehouses:  Inventory::ReportBranches.new(business).owned_warehouse_ids,
      comparison_rows:   comparison.branch_rows.map { |r| r.to_h.except(:branch).merge(branch_id: r.branch&.id) },
      comparison_wh:     comparison.warehouse_rows.map { |r| r.to_h.transform_values { |v| v.respond_to?(:id) ? v.id : v } },
      ledger:            Inventory::ConsumptionLedger.new(business, reasons: Inventory::ConsumptionLedger::ALL_CONSUMPTION).totals_by_branch_product,
      profit_rows:       profit.rows.map { |r| r.slice(:branch, :inventory, :expenses, :net) },
      non_sales:         profit.non_sales&.slice(:inventory, :net),
      unallocated:       profit.unallocated&.slice(:inventory),
      totals:            profit.totals.slice(:inventory, :net),
      attribution_owned: Inventory::IssueAttribution.resolve(actor: owner, warehouse: owned.reload).attributes,
      attribution_central: Inventory::IssueAttribution.resolve(actor: owner, warehouse: central.reload).error,
      cashier_access:    User.find(viewer.id).inventory_warehouse_ids(:view_products)
    }
  end

  it "every figure is identical before and after associating warehouses with locations" do
    viewer = cashier
    before = snapshot(viewer)
    expect(before[:cashier_access]).to eq([]) # Sales B owns no warehouse: its Branch Warehouse scope reaches none

    manager = Inventory::LocationWarehouseAssociation.new(actor: owner)
    expect(manager.call(branch_id: sales.id, warehouse_id: owned.id)).to be_ok      # its own
    expect(manager.call(branch_id: sales_b.id, warehouse_id: central.id)).to be_ok  # central with a Sales location
    expect(manager.call(branch_id: laundry.id, warehouse_id: spare.id)).to be_ok    # central with Laundry
    expect(manager.call(branch_id: hq.id, warehouse_id: legacy.id)).to be_ok        # unclassified with HQ

    after = snapshot(viewer)
    expect(after).to eq(before)
    expect(after[:cashier_access]).to eq([]) # still: association never grants access
    expect(after[:attribution_owned]).to include(branch_id: sales.id, cost_attribution: "warehouse_owner")
  end

  it "reconciles the Finance totals with the ledger, associations or not" do
    Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: laundry.id, warehouse_id: central.id)
    profit = Finance::Reports::BranchProfitability.new(business, year: today.year, month: today.month).call
    ledger = Inventory::ConsumptionLedger.new(business, from: today.beginning_of_month, to: today.end_of_month).cost_by_branch.values.sum

    expect(profit.totals[:inventory]).to eq(ledger)
    expect(profit.non_sales).to include(inventory: 70) # Laundry 4 + HQ 3, × 10 — inventory only, no payroll / expenses
    expect(profit.rows.map { |r| r[:branch] }).to eq([ "Sales A", "Sales B" ])
  end
end
