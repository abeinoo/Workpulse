require "rails_helper"

# Branch Profitability — the consolidated "Non-Sales Operational Branches" line
# and inactive Sales branches (2026-12-02 decisions):
#
#   * Sales branches keep their own rows; an inactive Sales branch has a row only
#     for a month with figures.
#   * Inventory consumption attributed to non-Sales branches (Laundry, HQ, …) is
#     shown once, on Table#non_sales — never Unallocated, never a branch row —
#     and counted once in the totals. Their payroll / direct / allocated
#     expenses stay out of the report.
#   * Totals reconcile with the consumption ledger; Expense Details shows the
#     same figure under the consolidated heading and still reconciles.
#
#   sales      : 10 × 12 = 120 consumption, 1,000 direct expense
#   laundry    : 5 × 10  =  50 consumption (+ 2,000 payroll, 300 expense — excluded)
#   hq         : 3 × 10  =  30 consumption
#   central    : 2 × 10  =  20 consumption, no branch (Unallocated)
RSpec.describe "Finance — non-Sales inventory and inactive Sales branches" do
  let(:business)  { create(:business) }
  let!(:sales)    { create(:branch, business: business, name: "Sales A") }
  let!(:laundry)  { create(:branch, business: business, name: "Laundry", branch_type: "laundry") }
  let!(:hq)       { create(:branch, business: business, name: "HQ", branch_type: "headquarters") }
  let(:warehouse) { business.warehouses.create!(name: "Main") }
  let(:product)   { business.products.create!(name: "Soap", sku: "SOAP-1", initial_cost_price: 0, average_cost_price: 0) }
  let(:category)  { create(:expense_category, business: business) }
  let(:year)      { Date.current.year }
  let(:month)     { Date.current.month }
  let(:period)    { create(:payroll_period, business: business, period_year: year, period_month: month) }

  def consume(branch, quantity, unit_cost = 10, on: Date.current)
    business.inventory_movements.create!(product: product, warehouse: warehouse, branch: branch, direction: "out",
                                         reason: "stock_issue", quantity: quantity, unit_cost: unit_cost, occurred_on: on)
  end

  def table(**opts) = Finance::Reports::BranchProfitability.new(business, year: year, month: month, **opts).call

  before do
    consume(sales, 10, 12)
    consume(laundry, 5)
    consume(hq, 3)
    consume(nil, 2)
    create(:expense, :approved, business: business, branch: sales, amount: 1_000, expense_category: category)

    # Non-Sales payroll and direct expenses: stay out of the report entirely.
    create(:expense, :approved, business: business, branch: laundry, amount: 300, expense_category: category)
    worker = create(:user, business: business)
    create(:shift_assignment, user: worker, branch: laundry, effective_from: Date.new(year, month, 1) - 1.month)
    create(:payroll_entry, payroll_period: period, user: worker, base_salary: 2_000, total_overtime: 0,
                           total_bonuses: 0, net_salary: 2_000)
  end

  describe Finance::Reports::BranchProfitability do
    it "keeps Sales branches as rows and never lists a non-Sales branch as one" do
      expect(table.rows.map { |r| r[:branch] }).to eq([ "Sales A" ])
      expect(table.rows.first).to include(inventory: 120, expenses: 1_000)
    end

    it "shows the non-Sales inventory once, on its own consolidated line — attributed, not Unallocated" do
      line = table.non_sales

      expect(line).to include(branch: I18n.t("finance.reports.non_sales_operational"), inventory: 80, net: -80,
                              revenue: 0, payroll: 0, expenses: 0)
      expect(line[:excluded]).to eq(%i[revenue payroll expenses])
      expect(table.unallocated).to include(inventory: 20) # the central consumption only
    end

    it "leaves non-Sales payroll and direct expenses out of the line and the totals" do
      expect(table.totals).to include(payroll: 0, expenses: 1_000)
    end

    it "counts every attributed and unattributed consumption exactly once — the totals reconcile with the ledger" do
      ledger_total = Inventory::ConsumptionLedger.new(business, from: Date.new(year, month, 1),
                                                                to: Date.new(year, month, 1).end_of_month).cost_by_branch.values.sum

      expect(ledger_total).to eq(120 + 50 + 30 + 20)
      expect(table.totals[:inventory]).to eq(ledger_total)
      expect(table.totals[:net]).to eq(-(1_000 + ledger_total))
    end

    it "has no consolidated line when no non-Sales branch consumed anything" do
      InventoryMovement.where(branch_id: [ laundry.id, hq.id ]).delete_all

      expect(table.non_sales).to be_nil
      expect(table.non_sales?).to be(false)
    end

    it "does not change the payroll gate: the line never carries payroll" do
      result = table(payroll_branch_ids: [ sales.id ])

      expect(result.non_sales).to include(payroll: 0, inventory: 80)
    end

    describe "inactive Sales branches" do
      let!(:closed_with_cost) { create(:branch, business: business, name: "Closed with cost") }
      let!(:closed_empty)     { create(:branch, business: business, name: "Closed empty") }

      before do
        consume(closed_with_cost, 4)
        closed_with_cost.update_columns(active: false)
        closed_empty.update_columns(active: false)
      end

      it "lists an inactive Sales branch with costs this month, and not one without" do
        names = table.rows.map { |r| r[:branch] }

        expect(names).to include("Closed with cost")
        expect(names).not_to include("Closed empty")
        expect(table.rows.find { |r| r[:branch] == "Closed with cost" }).to include(inventory: 40)
      end

      it "keeps its cost in the totals" do
        expect(table.totals[:inventory]).to eq(120 + 50 + 30 + 20 + 40)
      end

      it "does not list it in a month with no figures" do
        next_month = Date.new(year, month, 1).next_month
        result = Finance::Reports::BranchProfitability.new(business, year: next_month.year, month: next_month.month).call

        expect(result.rows.map { |r| r[:branch] }).not_to include("Closed with cost", "Closed empty")
      end
    end
  end

  describe Finance::Reports::ExpenseDetails do
    def details(**opts) = described_class.new(business, year: year, month: month, **opts).call
    def inventory_section(result) = result.sections.find { |s| s.key == :inventory }

    it "groups the non-Sales consumption per source branch under the consolidated heading" do
      groups = inventory_section(details).groups.index_by(&:label)
      heading = I18n.t("finance.reports.non_sales_operational")

      expect(groups.keys).to include("#{heading} — HQ", "#{heading} — Laundry")
      expect(groups["#{heading} — Laundry"].subtotal).to eq(50)
      expect(groups["#{heading} — HQ"].subtotal).to eq(30)
    end

    it "equals Branch Profitability's consolidated line and still reconciles" do
      result  = details
      heading = I18n.t("finance.reports.non_sales_operational")
      grouped = inventory_section(result).groups.select { |g| g.label.start_with?(heading) }.sum(&:subtotal)

      expect(grouped).to eq(table.non_sales[:inventory])
      expect(inventory_section(result).total).to eq(table.totals[:inventory])
      expect(result.reconciliation).to be_matches
    end

    it "keeps the Sales branch filter semantics: a filtered report has no non-Sales group" do
      result = details(branch_id: sales.id)

      expect(inventory_section(result).groups.map(&:label)).to eq([ "Sales A" ])
      expect(inventory_section(result).total).to eq(120)
      expect(result.reconciliation).to be_matches
    end

    it "keeps non-Sales payroll and expenses out of every section" do
      result = details

      expect(result.sections.find { |s| s.key == :payroll }.groups.map(&:label)).not_to include("Laundry")
      expect(result.sections.find { |s| s.key == :branch_expenses }.total).to eq(1_000)
    end

    it "includes an inactive Sales branch with costs, the same as Branch Profitability" do
      closed = create(:branch, business: business, name: "Closed")
      consume(closed, 1)
      closed.update_columns(active: false)

      result = details
      expect(inventory_section(result).groups.map(&:label)).to include("Closed")
      expect(result.reconciliation).to be_matches
    end
  end

  describe Finance::Reports::CsvExporter do
    it "exports the consolidated line once, with the columns it does not carry left blank" do
      csv  = CSV.parse(Finance::Reports::CsvExporter.new(table).to_csv.delete_prefix(Finance::Reports::CsvExporter::BOM))
      line = csv.find { |r| r.first == I18n.t("finance.reports.non_sales_operational") }

      expect(csv.count { |r| r.first == I18n.t("finance.reports.non_sales_operational") }).to eq(1)
      expect(line).to eq([ I18n.t("finance.reports.non_sales_operational"), nil, nil, "80.0", nil, "-80.0" ])
    end
  end
end
