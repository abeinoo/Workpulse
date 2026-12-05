require "rails_helper"

# The consolidated "Non-Sales Operational Branches" line on the screens that
# read Branch Profitability: its own table line and CSV line, counted once in
# the business-wide dashboard totals, never in a branch view, the branch chart,
# the ranking or the branch insights.
RSpec.describe "Finance — consolidated non-Sales inventory line", type: :request do
  let(:business)  { create(:business) }
  let!(:sales_a)  { create(:branch, business: business, name: "Sales A") }
  let!(:sales_b)  { create(:branch, business: business, name: "Sales B") }
  let!(:laundry)  { create(:branch, business: business, name: "Laundry X", branch_type: "laundry") }
  let(:owner)     { create(:user, :owner, business: business) }
  let(:warehouse) { business.warehouses.create!(name: "Main") }
  let(:product)   { business.products.create!(name: "Soap", sku: "SOAP-1", initial_cost_price: 0, average_cost_price: 0) }
  let(:category)  { create(:expense_category, business: business) }
  let(:label)     { I18n.t("finance.reports.non_sales_operational") }

  before do
    business.inventory_movements.create!(product: product, warehouse: warehouse, branch: laundry, direction: "out",
                                         reason: "stock_issue", quantity: 7, unit_cost: 10, occurred_on: Date.current)
    create(:expense, :approved, business: business, branch: sales_a, amount: 1_000, expense_category: category)
    create(:expense, :approved, business: business, branch: sales_b, amount: 500, expense_category: category)
    sign_in owner
  end

  describe "Branch Profitability report" do
    it "shows the line once, after the branches, with its note — and never as a branch in the chart or ranking" do
      get finance_branch_profitability_report_path

      expect(response).to have_http_status(:ok)
      body = Nokogiri::HTML(response.body)
      expect(body.css("[data-testid='report-non-sales-row']").size).to eq(1)
      expect(body.css("[data-testid='report-non-sales-row']").text).to include(label)
      expect(body.css("[data-testid='non-sales-note']").size).to eq(1)
      expect(response.body).not_to include("Laundry X")
    end

    it "exports the line to CSV once" do
      get finance_branch_profitability_report_path(format: :csv)

      expect(response.body.scan(label).size).to eq(1)
      expect(response.body).not_to include("Laundry X")
    end
  end

  describe "Finance dashboard" do
    def values = response.body.scan(/data-count-up-target-value="(-?[\d.]+)"/).flatten

    it "counts the line once in the business-wide net profit" do
      get finance_root_path

      expect(response).to have_http_status(:ok)
      expect(values).to include("-1570.0") # −(1,000 + 500 expenses + 70 non-Sales inventory)
    end

    it "leaves it out of a single-branch view" do
      get finance_root_path, params: { branch_id: sales_a.id }

      expect(values).to include("-1000.0")
      expect(values).not_to include("-1570.0", "-1070.0")
    end

    it "never ranks it among the branches" do
      get finance_root_path

      expect(response.body).not_to include(I18n.t("finance.dashboard.insights.best_branch.title", branch: label))
      expect(response.body).not_to include(I18n.t("finance.dashboard.insights.worst_branch.title", branch: label))
    end
  end
end
