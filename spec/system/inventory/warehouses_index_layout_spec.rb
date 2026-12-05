require "rails_helper"

# Warehouses index without the Type column (2026-12-03, UI only): the remaining
# columns line up with their headers on a desktop, and the table neither
# overflows on a phone (card layout) nor in Arabic (RTL).
RSpec.describe "Warehouses index layout (browser)", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }

  before do
    business.warehouses.create!(name: "Riyadh Central", kind: "central", description: "Bulk stock")
    business.warehouses.create!(name: "المخزن الرئيسي") # unclassified
    branch_warehouse_for(shubra, name: "Shubra – المخزن")
  end

  after { page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride") }

  def emulate(width)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: 900, deviceScaleFactor: 1, mobile: width < 600)
  end

  def no_horizontal_overflow? = page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")

  it "aligns every remaining column with its header on a desktop" do
    emulate(1280)
    sign_in owner
    visit inventory_warehouses_path

    expect(page).to have_css("table tbody tr", count: 3)
    expect(page).to have_no_css(".filter-tabs")
    expect(all("table thead th").map(&:text)).not_to include(I18n.t("inventory.warehouses.kind"))
    aligned = page.evaluate_script(<<~JS)
      (() => {
        const heads = [...document.querySelectorAll("table thead th")].map((th) => Math.round(th.getBoundingClientRect().left));
        return [...document.querySelectorAll("table tbody tr")].every((tr) =>
          [...tr.children].map((td) => Math.round(td.getBoundingClientRect().left)).every((x, i) => Math.abs(x - heads[i]) <= 1));
      })()
    JS
    expect(aligned).to be(true)
    expect(no_horizontal_overflow?).to be(true)
  end

  it "fits a phone in Arabic (RTL)" do
    owner.update!(preferred_locale: "ar")
    emulate(390)
    sign_in owner
    visit inventory_warehouses_path

    expect(page).to have_css("html[dir='rtl']")
    expect(page).to have_css("table tbody tr", count: 3)
    expect(page).to have_no_text(I18n.t("inventory.warehouses.kinds.central", locale: :ar), exact: true)
    expect(no_horizontal_overflow?).to be(true)
  end
end
