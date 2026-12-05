require "rails_helper"
require "csv"

# Branch comparison (2026-12-02 model): consumption per branch from
# Inventory::ConsumptionLedger (attributed on the transaction, wherever issued
# from); a branch's stock and coverage are those of its OWN warehouse
# (Warehouse.branch_id); central stock is shown once, in the warehouse section,
# never on a branch row. No supply links, configured or inferred.
RSpec.describe Inventory::Reports::BranchComparison, type: :model do
  let(:business) { create(:business) }
  let(:user)     { create(:user, :super_admin, business: business) }
  let(:from)  { Date.new(2026, 9, 1) }
  let(:to)    { Date.new(2026, 9, 10) } # 10 days
  let(:today) { to }
  let(:nasr)     { business.branches.create!(name: "Nasr", active: true) }    # consumes from central only
  let(:shubra)   { business.branches.create!(name: "Shubra", active: true) }  # consumes from central only
  let(:zamalek)  { business.branches.create!(name: "Zamalek", active: true) } # owns Outlet
  let(:quiet)    { business.branches.create!(name: "Quiet", active: true) }   # owns a warehouse, no consumption of this product
  let(:main)     { business.warehouses.create!(name: "Main", kind: "central") }
  let(:outlet)   { branch_warehouse("Outlet", zamalek) }
  let(:quiet_wh) { branch_warehouse("Quiet store", quiet) }
  let(:product) do
    business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10)
  end
  let(:other_product) do
    business.products.create!(name: "Wax", sku: "WX-1", initial_cost_price: 4, average_cost_price: 4)
  end

  # A branch's own warehouse, existing since before the period.
  def branch_warehouse(name, branch)
    business.warehouses.create!(name: name, kind: "branch", branch: branch).tap { |w| w.update_column(:created_at, from - 30) }
  end

  def receive(qty:, wh: main, on: from, item: product)
    r = business.goods_receipts.build(warehouse: wh, received_on: on)
    r.items.build(product: item, quantity: qty, unit_cost: 10)
    Inventory::GoodsReceiptPoster.new(r).call.tap { |res| expect(res.ok?).to be(true) }.receipt
  end

  # The issue's branch is its recorded beneficiary (a central issue may name one).
  def issue(qty:, branch:, wh: main, on: from + 1, item: product)
    i = business.stock_issues.build(warehouse: wh, branch: branch, issued_on: on)
    i.items.build(product: item, quantity: qty)
    approve_and_post_stock_issue(i).tap { |res| expect(res.ok?).to be(true) }.issue
  end

  def transfer(qty:, on: from + 2)
    t = business.stock_transfers.build(source_warehouse: main, destination_warehouse: outlet, transferred_on: on)
    t.items.build(product: product, quantity: qty)
    post_stock_transfer(t).tap { |res| expect(res.ok?).to be(true) }.transfer
  end

  def adjust(diff:, wh: main, on: from + 3)
    a = business.stock_adjustments.build(warehouse: wh, adjusted_on: on, reason: "manual_correction")
    a.items.build(product: product, quantity_difference: diff)
    Inventory::AdjustmentPoster.new(a).call.tap { |res| expect(res.ok?).to be(true) }.adjustment
  end

  def void(doc, on:)
    travel_to(Time.zone.local(on.year, on.month, on.day, 12)) do
      Inventory::DocumentVoider.new(doc, user: user, reason: "mistake").call.tap { |res| expect(res.ok?).to be(true) }
    end
  end

  def report(**opts) = described_class.new(business, product_id: product.id, from: from, to: to, today: today, **opts)
  def branch_row(r, br) = r.branch_rows.find { |row| row.branch == br }
  def wh_row(r, wh)     = r.warehouse_rows.find { |row| row.warehouse == wh }

  before do
    quiet_wh
    receive(qty: 5, on: from - 10)                 # opening stock before the period (main)
    receive(qty: 100)                              # main +100
    receive(qty: 20, wh: outlet)                   # outlet +20
    receive(qty: 30, item: other_product)
    issue(qty: 30, branch: nasr)                   # central → beneficiary Nasr
    issue(qty: 12, branch: shubra)                 # central → beneficiary Shubra
    issue(qty: 6,  branch: zamalek, wh: outlet)    # Zamalek's own warehouse
    issue(qty: 2,  branch: quiet, item: other_product) # other product only
    transfer(qty: 15)                              # main −15 / outlet +15 (replenishment, not consumption)
    adjust(diff: 4)                                # main +4
    adjust(diff: -3)                               # main −3
  end

  describe "branch rows" do
    it "one row per branch: its own warehouse (if any) and branch-attributed consumption" do
      r = report
      expect(r.branch_rows.map { |row| [ row.branch.name, row.warehouse&.name, row.net_consumption ] })
        .to eq([ [ "Nasr", nil, 30 ], [ "Shubra", nil, 12 ], [ "Zamalek", "Outlet", 6 ], [ "Quiet", "Quiet store", 0 ] ])
      expect(r.total_consumption).to eq(48)
      expect(branch_row(r, nasr).share.round(2)).to eq(62.5)
      expect(branch_row(r, nasr).avg_daily_consumption).to eq(3)
    end

    it "never puts central stock on a branch row — it is counted once, in the warehouse section" do
      r = report
      expect(branch_row(r, nasr)).to have_attributes(warehouse: nil, warehouse_stock: nil, coverage_days: nil)
      expect(r.total_stock).to eq(product.current_stock)
    end

    it "gives a branch its own warehouse's stock and coverage = own stock / daily consumption issued from it" do
      row = branch_row(report, zamalek)
      expect(row.warehouse_stock).to eq(29)         # 20 + 15 − 6
      expect(row.own_warehouse_consumption).to eq(6)
      expect(row.coverage_days.round(2)).to eq(48.33) # 29 / (6 / 10)
    end

    it "keeps coverage on the own warehouse even when the branch also consumes from central" do
      issue(qty: 4, branch: zamalek, wh: main) # central issue whose beneficiary is Zamalek
      row = branch_row(report, zamalek)
      expect(row.net_consumption).to eq(10)          # all consumption attributed to Zamalek
      expect(row.own_warehouse_consumption).to eq(6) # only what left its own warehouse
      expect(row.coverage_days.round(2)).to eq(48.33)
    end

    it "takes a warehouse that came into use inside the period over its own days only" do
      maadi = business.branches.create!(name: "Maadi", active: true)
      store = travel_to(Time.zone.local(2026, 9, 6, 9)) { business.warehouses.create!(name: "Maadi store", kind: "branch", branch: maadi) }
      t = business.stock_transfers.build(source_warehouse: main, destination_warehouse: store, transferred_on: from + 5)
      t.items.build(product: product, quantity: 10)
      expect(post_stock_transfer(t)).to be_ok
      issue(qty: 2, branch: maadi, wh: store, on: from + 7)

      row = branch_row(report, maadi)
      expect(row.warehouse_stock).to eq(8)
      expect(row.coverage_days).to eq(20) # 8 / (2 / 5 days: 6–10 Sep), not 8 / (2 / 10)
    end

    it "lists a branch owning a warehouse but not consuming this product as zero, excluded from highest/lowest" do
      r = report
      expect(branch_row(r, quiet).net_consumption).to eq(0)
      expect(branch_row(r, quiet)).not_to be_consuming
      expect(r.highest_branch.branch).to eq(nasr)
      expect(r.lowest_branch.branch).to eq(zamalek)
      expect(r.consuming_branch_count).to eq(3)
    end

    it "nets a voided issue on the original branch and never counts it twice" do
      voided = issue(qty: 7, branch: nasr, on: from + 4)
      void(voided, on: from + 5)
      row = branch_row(report, nasr)
      expect([ row.issued, row.reversed, row.net_consumption ]).to eq([ 37, 7, 30 ])
      expect(branch_row(report, shubra).reversed).to eq(0)
    end

    it "excludes draft / pending / approved / rejected / cancelled issues" do
      %w[draft pending_approval approved rejected cancelled].each do |status|
        i = business.stock_issues.build(warehouse: main, branch: nasr, issued_on: from + 1, status: status)
        i.items.build(product: product, quantity: 9)
        i.save!
      end
      expect(branch_row(report, nasr).net_consumption).to eq(30)
    end

    it "shows central consumption with no beneficiary once, on the Unallocated line" do
      issue(qty: 3, branch: nil)
      r = report
      expect(r.unallocated_row.net_consumption).to eq(3)
      expect(r.total_consumption).to eq(51)
    end
  end

  describe "warehouse reconciliation" do
    it "opening + receipts + transfers in + adjustments in − consumption − transfers out − adjustments out ± reversals = closing = current stock" do
      voided = issue(qty: 7, branch: nasr, on: from + 4)
      void(voided, on: from + 5)
      r = report
      main_row = wh_row(r, main)
      expect(main_row.opening).to eq(5)
      expect([ main_row.receipts, main_row.transfers_in, main_row.transfers_out ]).to eq([ 100, 0, 15 ])
      expect([ main_row.adjustments_in, main_row.adjustments_out ]).to eq([ 4, 3 ])
      expect([ main_row.consumption, main_row.reversals ]).to eq([ 49, 7 ]) # 30 + 12 + 7 issued, 7 reversed
      expect(main_row.closing).to eq(5 + 100 + 0 + 4 - 49 - 15 - 3 + 7)
      expect(main_row.closing).to eq(product.stock_in(main))
      expect(main_row).to be_reconciles

      outlet_row = wh_row(r, outlet)
      expect(outlet_row.closing).to eq(product.stock_in(outlet))
      current = Inventory::Reports::CurrentStock.new(business).rows.find { |row| row.product == product }
      expect(r.warehouse_rows.sum(&:closing)).to eq(current.on_hand)
    end

    it "shows each warehouse once with its owner: central has none, a branch warehouse its branch" do
      r = report
      expect(r.warehouse_rows.map(&:warehouse)).to eq([ main, outlet ]) # Quiet store holds none of this product
      expect(wh_row(r, main)).to have_attributes(owner: nil, central?: true)
      expect(wh_row(r, outlet)).to have_attributes(owner: zamalek, central?: false)
    end

    it "covers a central warehouse by its outflow (consumption + transfers out), a branch warehouse by its consumption" do
      r = report
      main_row = wh_row(r, main)
      expect(main_row.avg_daily_outflow).to eq(5.7)                             # (30 + 12 + 15) / 10
      expect(main_row.coverage_days).to eq(product.stock_in(main) / 5.7r)
      expect(wh_row(r, outlet).coverage_days).to eq(product.stock_in(outlet) / 0.6r) # 6 / 10, transfers in are not outflow
    end

    it "closing is the balance at the end of the period, not today's, for a past period" do
      issue(qty: 1, branch: nasr, on: to + 1)
      r = report
      expect(wh_row(r, main).closing).to eq(product.stock_in(main) + 1)
      expect(wh_row(r, main)).not_to be_reconciles
      expect(r.period_includes_today?).to be(true) # today == to in this spec
    end
  end

  describe "filters" do
    it "date range limits flows and consumption but not current stock" do
      r = report(from: from + 2, to: to)
      expect(branch_row(r, nasr)).to be_nil # no consumption in the window and no warehouse of its own
      expect(wh_row(r, main).opening).to eq(5 + 100 - 30 - 12) # this product only, before from+2
      expect(wh_row(r, main).current_stock).to eq(product.stock_in(main))
    end

    it "a branch-warehouse filter keeps that warehouse, its owner and what was issued from it" do
      r = report(warehouse_ids: [ outlet.id ])
      expect(r.warehouse_rows.map(&:warehouse)).to eq([ outlet ])
      expect(r.branch_rows.map(&:branch)).to eq([ zamalek ])
      expect(r.selectable_branches).to eq([ zamalek ])
      expect(r.total_consumption).to eq(6)
    end

    it "a central-warehouse filter keeps the beneficiaries of its issues and never another branch's own warehouse" do
      r = report(warehouse_ids: [ main.id ])
      expect(r.branch_rows.map(&:branch)).to eq([ nasr, shubra ])
      expect(r.branch_rows.map(&:warehouse).uniq).to eq([ nil ])
      expect(r.selectable_branches).to contain_exactly(nasr, shubra, quiet) # quiet: attributed issue of another product
      expect(r.selectable_branches).not_to include(zamalek)
    end

    it "branch filter keeps that branch only" do
      expect(report(branch_id: shubra.id).branch_rows.map(&:branch)).to eq([ shubra ])
    end
  end

  describe "drill-down" do
    it "uses the Stock Movement query for the branch: its issues and reversals with ledger balances" do
      voided = issue(qty: 7, branch: nasr, on: from + 4)
      void(voided, on: from + 5)
      drill = report.movements_for(nasr.id)
      rows = drill.page(1, 25)
      expect(rows.map(&:reason)).to eq(%w[reversal stock_issue stock_issue])
      expect(rows.map(&:warehouse).uniq).to eq([ main ])
      all_main = Inventory::Reports::Movements.new(business, product_id: product.id, warehouse_ids: [ main.id ]).rows
      rows.each do |row|
        same = all_main.find { |m| m.movement.id == row.movement.id }
        expect([ row.balance_before, row.balance_after ]).to eq([ same.balance_before, same.balance_after ])
      end
    end
  end

  describe "export" do
    it "CSV and XLSX contain the branch rows and warehouse rows as computed" do
      r = report
      export = Inventory::Reports::BranchComparisonExport.new(r)
      csv = CSV.parse(export.to_csv.delete_prefix("\uFEFF"))
      expect(csv.first).to eq([ "Shampoo", "SH-1", from.iso8601, to.iso8601 ])
      branch_block = csv[3, r.branch_rows.size]
      expect(branch_block.map { |row| [ row[0], row[1], row[5].to_d ] })
        .to eq(r.branch_rows.map { |b| [ b.branch.name, b.warehouse&.name, b.net_consumption ] })
      warehouse_header = csv.index { |row| row.first == I18n.t("inventory.reports.branch_comparison.export.columns.warehouse") }
      expect(csv[warehouse_header + 1][0, 2]).to eq([ "Main", I18n.t("inventory.reports.branch_comparison.export.owner.central") ])
      expect(csv[warehouse_header + 2][0, 2]).to eq([ "Outlet", "Zamalek" ])

      book = Roo::Excelx.new(StringIO.new(export.to_xlsx))
      expect(book.sheets.size).to eq(2)
      expect(book.sheet(0).last_row).to eq(1 + r.branch_rows.size)
      expect(book.sheet(1).last_row).to eq(1 + r.warehouse_rows.size)
      expect(book.sheet(1).row(2)[10].to_d).to eq(r.warehouse_rows.first.closing)
    end
  end

  it "is not ready without a product" do
    r = described_class.new(business, product_id: nil)
    expect(r.ready?).to be(false)
    expect(r.branch_rows).to eq([])
  end
end
