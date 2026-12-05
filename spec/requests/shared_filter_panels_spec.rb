require "rails_helper"

# Every list page converted to the shared collapsible filter panel
# (shared/_filter_panel): collapsed on load, an accessible Filters toggle bound
# to the panel body, the applied-filter count, and every applied value kept in
# the (collapsed) form — so collapsing never resets a filter. One filter per
# page is applied, taken from the page's own options, so the spec follows each
# page's real choices.
RSpec.describe "Shared collapsible filter panels", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:branch)  { create(:branch, business: business, name: "Main Branch") }
  let!(:staffer) { create(:user, business: business, first_name: "Sara") }
  let!(:store)   { business.warehouses.create!(name: "Main Store") }
  # Branch and warehouse selects render only when there is a choice to make.
  let!(:branch2) { create(:branch, business: business, name: "Second Branch") }
  let!(:store2)  { business.warehouses.create!(name: "Second Store") }

  before { sign_in owner }

  def doc = Nokogiri::HTML(response.body)
  def body_el = doc.at_css("[data-testid='filter-panel-body']")
  def toggle_el = doc.at_css("[data-testid='filter-panel-toggle']")
  def count_text = doc.at_css("[data-testid='filter-panel-count'] [aria-hidden='true']")&.text&.strip

  # page => the filter (a select inside the panel) the example applies.
  PAGES = {
    # Employees
    adjustments:               [ :adjustments_path, :review_status ],
    employee_requests:         [ :employee_requests_path, :status ],
    employee_data_requests:    [ :employee_data_requests_path, :status ],
    attendance_records:        [ :attendance_records_path, :status ],
    admin_attendance_records:  [ :admin_attendance_records_path, :branch_id ],
    biometric_punch_logs:      [ :admin_biometric_punch_logs_path, :branch_id ],
    shift_assignments:         [ :shift_assignments_path, :source ],
    # Finance
    finance_dashboard:         [ :finance_root_path, :payment_source ],
    expenses:                  [ :finance_expenses_path, :status ],
    daily_reconciliations:     [ :finance_daily_reconciliations_path, :status ],
    balance_requests:          [ :finance_balance_requests_path, :status ],
    deposit_verifications:     [ :finance_deposit_verifications_path, :branch_id ],
    sales_imports:             [ :finance_sales_imports_path, :status ],
    branch_profitability:      [ :finance_branch_profitability_report_path, :branch_id ],
    # Inventory
    products:                  [ :inventory_products_path, :stock_status ],
    goods_receipts:            [ :inventory_goods_receipts_path, :approval_status ],
    purchase_requests:         [ :inventory_purchase_requests_path, :status ],
    stock_issues:              [ :inventory_stock_issues_path, :status ],
    stock_transfers:           [ :inventory_stock_transfers_path, :source_warehouse_id ],
    stock_counts:              [ :inventory_stock_counts_path, :status ],
    current_stock_report:      [ :inventory_current_stock_report_path, :stock_status ],
    consumption_report:        [ :inventory_consumption_report_path, :warehouse_id ],
    # Laundry
    laundry_batches:           [ :laundry_laundry_batches_path, :status ],
    towel_transfers:           [ :laundry_towel_transfers_path, :status ],
    laundry_consumption:       [ :laundry_reports_branch_consumption_path, :branch_id ],
    # Performance
    reviews:                   [ :performance_reviews_path, :status ],
    trend_report:              [ :performance_trend_report_path, :employee_id ]
  }.freeze

  PAGES.each do |page, (path_helper, filter)|
    describe page.to_s do
      it "renders the filters collapsed, with an accessible toggle and no count" do
        get send(path_helper)
        expect(response).to have_http_status(:ok)
        expect(doc.css("[data-testid='filter-panel']").size).to eq(1)
        expect(body_el).to have_attribute("hidden")
        expect(toggle_el["aria-expanded"]).to eq("false")
        expect(toggle_el["aria-controls"]).to eq(body_el["id"])
        expect(count_text).to be_nil
        expect(body_el.at_css("select[name='#{filter}']")).to be_present, "#{filter} is not inside the panel"
      end

      it "counts an applied #{filter} filter and keeps its value" do
        get send(path_helper)
        option = body_el.css("select[name='#{filter}'] option").map { |o| o["value"] }.find(&:present?)
        expect(option).to be_present, "no #{filter} choice to apply on #{page}"

        get send(path_helper, filter => option)
        expect(response).to have_http_status(:ok)
        expect(body_el).to have_attribute("hidden")
        expect(count_text).to eq("1")
        expect(body_el.at_css("select[name='#{filter}'] option[selected]")&.[]("value")).to eq(option)
      end
    end
  end

  describe "search stays visible outside the collapsed panel" do
    {
      adjustments:        :adjustments_path,
      attendance_records: :attendance_records_path,
      shift_assignments:  :shift_assignments_path,
      products:           :inventory_products_path,
      purchase_requests:  :inventory_purchase_requests_path,
      stock_issues:       :inventory_stock_issues_path,
      stock_transfers:    :inventory_stock_transfers_path
    }.each do |page, path_helper|
      it "#{page}: keeps the search term, never counts it, and submits it with the filters" do
        get send(path_helper, q: "zzz")
        expect(response).to have_http_status(:ok)
        page_doc = doc
        search = page_doc.at_css(".filter-panel__toolbar input[name='q']")
        body   = page_doc.at_css("[data-testid='filter-panel-body']")
        expect(search["value"]).to eq("zzz")
        expect(body.at_css("input[name='q']")).to be_nil
        expect(page_doc.at_css("[data-testid='filter-panel-count']")).to be_nil
        # Toolbar and panel belong to the same form, so the search submits with the filters.
        expect(search.ancestors("form").first.path).to eq(body.ancestors("form").first.path)
      end
    end
  end

  describe "defaults are not counted" do
    it "Finance dashboard: the current month is the default range" do
      get finance_root_path(from: Date.current.beginning_of_month, to: Date.current.end_of_month)
      expect(count_text).to be_nil
      get finance_root_path(from: 1.month.ago.beginning_of_month, to: 1.month.ago.end_of_month)
      expect(count_text).to eq("2")
    end

    it "Performance trend: the current year is the default" do
      get performance_trend_report_path(year: Date.current.year)
      expect(count_text).to be_nil
      get performance_trend_report_path(year: Date.current.year - 1)
      expect(count_text).to eq("1")
    end
  end

  it "keeps the Finance dashboard's active-filter chips visible outside the panel" do
    get finance_root_path(payment_source: Expense::PAYMENT_SOURCES.first)
    chips = doc.at_css(".filter-chips")
    expect(chips).to be_present
    expect(chips.ancestors("[data-testid='filter-panel-body']")).to be_empty
  end

  it "opens a report's filters while its required product is missing" do
    get inventory_branch_comparison_report_path
    expect(body_el).not_to have_attribute("hidden")
    expect(toggle_el["aria-expanded"]).to eq("true")
  end

  it "keeps pagination links carrying the applied filters" do
    get adjustments_path(review_status: "approved")
    doc.css(".pagination a").each { |a| expect(a["href"]).to include("review_status=approved") }
  end
end
