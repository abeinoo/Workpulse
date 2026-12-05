require "rails_helper"

# The shared collapsible filter panel in a real browser: collapsed on load,
# the Filters button opens and closes it (aria-expanded follows), an applied
# filter is kept and counted after the page reloads, search stays usable while
# collapsed, Turbo navigation keeps it working, in English and Arabic. Plus
# Products sorting through the visible sort select.
RSpec.describe "Shared filter panel", type: :system do
  let(:business) { create(:business) }
  let(:owner)    { create(:user, :owner, business: business) }
  let!(:branch)  { create(:branch, business: business, branch_type: "sales") }
  let!(:store)   { business.warehouses.create!(name: "Main Store") }

  def emulate(width, height: 900)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
                                    width: width, height: height, deviceScaleFactor: 1, mobile: width < 768)
  end

  def panel_open? = find("[data-testid='filter-panel-toggle']")["aria-expanded"] == "true"
  def no_horizontal_overflow? = page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")

  { "en" => "ltr", "ar" => "rtl" }.each do |locale, dir|
    it "opens, filters and collapses the Expenses filters (#{locale.upcase} #{dir.upcase})" do
      owner.update!(preferred_locale: locale)
      sign_in owner
      emulate(1440)
      visit finance_expenses_path
      expect(page).to have_css("html[dir='#{dir}']")

      expect(page).to have_css("[data-testid='filter-panel-body']", visible: :hidden)
      expect(panel_open?).to be(false)
      expect(page).to have_no_css("[data-testid='filter-panel-count']")

      find("[data-testid='filter-panel-toggle']").click
      expect(page).to have_css("[data-testid='filter-panel-body']", visible: true)
      expect(panel_open?).to be(true)

      status_label = I18n.t("finance.expenses.statuses.approved", locale: locale)
      within("[data-testid='filter-panel-body']") do
        find("select[name='status']").select(status_label)
        find("[type='submit']").click
      end

      expect(page).to have_current_path(/status=approved/)
      expect(page).to have_css("[data-testid='filter-panel-body']", visible: :hidden)
      expect(find("[data-testid='filter-panel-count'] [aria-hidden='true']").text).to eq("1")

      find("[data-testid='filter-panel-toggle']").click
      expect(find("[data-testid='filter-panel-body'] select[name='status']").value).to eq("approved")
      find("[data-testid='filter-panel-toggle']").click
      expect(page).to have_css("[data-testid='filter-panel-body']", visible: :hidden)
      expect(panel_open?).to be(false)
      expect(no_horizontal_overflow?).to be(true)
    end
  end

  it "searches while the filters stay collapsed, and survives Turbo navigation" do
    sign_in owner
    emulate(1440)
    visit inventory_purchase_requests_path(status: "draft")
    expect(find("[data-testid='filter-panel-count'] [aria-hidden='true']").text).to eq("1")

    find(".filter-panel__toolbar input[name='q']").fill_in(with: "nothing-matches")
    find(".filter-panel__toolbar input[name='q']").send_keys(:enter)
    expect(page).to have_current_path(/q=nothing-matches/)
    expect(page).to have_current_path(/status=draft/)
    expect(find(".filter-panel__toolbar input[name='q']").value).to eq("nothing-matches")
    expect(find("[data-testid='filter-panel-count'] [aria-hidden='true']").text).to eq("1")

    # Leave through the app's navigation and come back: the controller reconnects.
    find(".app-rail a[data-testid='rail-finance']").click
    expect(page).to have_css(".ws--finance")
    page.go_back
    expect(page).to have_css(".ws--inventory")
    find("[data-testid='filter-panel-toggle']").click
    expect(page).to have_css("[data-testid='filter-panel-body']", visible: true)
  end

  it "works on a phone without sideways scrolling" do
    sign_in owner
    emulate(390, height: 844)
    visit inventory_goods_receipts_path
    find("[data-testid='filter-panel-toggle']").click
    expect(page).to have_css("[data-testid='filter-panel-body']", visible: true)
    expect(no_horizontal_overflow?).to be(true)
  end

  describe "Products sorting" do
    before do
      %w[Cherry Apple Banana].each_with_index do |name, i|
        product = business.products.create!(name: name, sku: "S-#{i}", average_cost_price: (i + 1) * 5)
        InventoryMovement.create!(business: business, product: product, warehouse: store, branch: branch, direction: :in,
                                  reason: :opening_balance, quantity: (i + 1) * 3, unit_cost: 1, occurred_on: Date.current)
      end
    end

    def listed = all(".product-cell__name").map(&:text)

    { "en" => "ltr", "ar" => "rtl" }.each do |locale, dir|
      it "re-orders the list from the visible sort select, keeping the search (#{locale.upcase} #{dir.upcase})" do
        owner.update!(preferred_locale: locale)
        sign_in owner
        emulate(1440)
        visit inventory_products_path(q: "a")
        expect(listed).to eq(%w[Apple Banana]) # Cherry has no "a"

        find("[data-testid='products-sort']").select(I18n.t("inventory.products.index.sort.stock_desc", locale: locale))
        expect(page).to have_current_path(/sort=stock_desc/)
        expect(page).to have_current_path(/q=a/)
        expect(listed).to eq(%w[Banana Apple]) # 9 > 6
        expect(find("[data-testid='filter-panel-body']", visible: :hidden)).not_to be_visible
        expect(no_horizontal_overflow?).to be(true)
      end
    end
  end
end
