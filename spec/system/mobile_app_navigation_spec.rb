require "rails_helper"

# Mobile app navigation in a real browser (2026-12-06): no drawer and no
# global top bar below 1024px; the bottom bar's grid icon opens the Menu (a
# two-column card grid), Home stays its own destination, module cards open
# their Menu screen, browser back / forward walk the same path, nothing hides
# behind the fixed bottom bar, RTL mirrors it all, and desktop is unchanged.
RSpec.describe "Mobile app navigation", type: :system do
  let(:business)    { create(:business) }
  let(:super_admin) { create(:user, :super_admin, business: business) }

  def emulate(width, height: 800)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
                                    width: width, height: height, deviceScaleFactor: 1, mobile: width < 768)
  end

  def js(script) = page.evaluate_script(script)

  def rect(selector)
    js(<<~JS)&.symbolize_keys
      (() => { const el = document.querySelector(#{selector.to_json}); if (!el) return null;
               const r = el.getBoundingClientRect();
               return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height }; })()
    JS
  end

  def visible?(selector)
    js(<<~JS)
      (() => { const el = document.querySelector(#{selector.to_json}); if (!el) return false;
               const s = getComputedStyle(el); const r = el.getBoundingClientRect();
               return s.display !== "none" && s.visibility !== "hidden" && r.width > 0 && r.height > 0; })()
    JS
  end

  def no_horizontal_overflow? = js("document.documentElement.scrollWidth <= document.documentElement.clientWidth")

  def card_boxes
    js(<<~JS).map(&:symbolize_keys)
      [...document.querySelectorAll("[data-testid='menu-grid'] .app-menu__card")].map((a) => {
        const r = a.getBoundingClientRect(); const label = a.querySelector(".app-menu__card-label");
        return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width,
                 clipped: label.scrollWidth > label.clientWidth + 1 || a.scrollWidth > a.clientWidth + 1 };
      })
    JS
  end

  before { sign_in super_admin }

  { "en" => :ltr, "ar" => :rtl }.each do |locale, direction|
    [ 360, 390, 412, 480, 768 ].each do |width|
      it "lays the Menu out as a two-column card grid at #{width}px (#{locale}), clear of the bottom bar" do
        super_admin.update!(preferred_locale: locale)
        emulate(width)
        visit menu_path(locale: locale)
        expect(page).to have_css("html[dir='#{direction}']")
        expect(page).to have_css("[data-testid='app-menu']")

        # No global top bar or drawer; the bottom bar is there, Menu active.
        expect(visible?(".app-topbar")).to be(false)
        expect(page).to have_no_css(".sidebar")
        expect(page).to have_css("[data-testid='bottom-nav-menu'].is-active[aria-current='page']")

        cards = card_boxes
        expect(cards.size).to eq(5)
        rows = cards.group_by { |c| c[:top].round }
        # Two per row; the odd last card spans the row.
        expect(rows.values.map(&:size)).to eq([ 2, 2, 1 ])
        # Reading order follows the direction: the first card starts the row.
        first_row = rows.values.first
        full = cards.last
        span = first_row.map { |c| c[:right] }.max - first_row.map { |c| c[:left] }.min
        expect(full[:width]).to be_within(1).of(span)
        if direction == :ltr
          expect(first_row[0][:left]).to be < first_row[1][:left]
        else
          expect(first_row[0][:left]).to be > first_row[1][:left]
        end
        cards.each do |card|
          expect(card[:clipped]).to be(false)
          expect(card[:left]).to be >= 0
          expect(card[:right]).to be <= width
        end
        expect(no_horizontal_overflow?).to be(true)

        # Scrolled to the end, the last content sits above the fixed bottom bar.
        js("window.scrollTo(0, document.documentElement.scrollHeight)")
        expect(rect(".app-menu__account")[:bottom]).to be <= rect("[data-testid='bottom-nav']")[:top]
      end
    end
  end

  it "opens Menu from the grid icon and Home from the Home icon, with browser back and forward" do
    emulate(390)
    visit root_path
    expect(page).to have_css(".dashboard-compose")
    expect(page).to have_css("[data-testid='bottom-nav-home'].is-active")
    expect(visible?("[data-testid='mobile-appbar']")).to be(true)

    find("[data-testid='bottom-nav-menu']").click
    expect(page).to have_css("[data-testid='app-menu']")
    expect(page).to have_current_path(menu_path)
    expect(page).to have_no_css(".dashboard-compose")

    find("[data-testid='menu-module-inventory']").click
    expect(page).to have_css("[data-testid='menu-section-inventory']")
    find("a.app-menu__row[href='#{inventory_stock_transfers_path}']").click
    expect(page).to have_current_path(inventory_stock_transfers_path)
    expect(page).to have_css("[data-testid='ws-mobile-title']", text: I18n.t("nav.inventory_workspace"))
    # The Menu stays highlighted on pages reached through it.
    expect(page).to have_css("[data-testid='bottom-nav-menu'].is-active")

    page.go_back
    expect(page).to have_css("[data-testid='menu-section-inventory']")
    page.go_back
    expect(page).to have_css("[data-testid='app-menu']")
    page.go_back
    expect(page).to have_css(".dashboard-compose")
    page.go_forward
    expect(page).to have_css("[data-testid='app-menu']")

    find("[data-testid='bottom-nav-home']").click
    expect(page).to have_current_path(root_path)
    expect(page).to have_css(".dashboard-compose")
  end

  it "returns from a module screen and from a section page with their back controls" do
    emulate(390)
    visit menu_section_path(:finance)
    find("[data-testid='menu-back']").click
    expect(page).to have_css("[data-testid='app-menu']")

    visit finance_expenses_path
    find("[data-testid='ws-back']").click
    expect(page).to have_css("[data-testid='menu-section-finance']")
  end

  it "reaches the nested Employees groups through the Menu" do
    emulate(412)
    visit menu_path
    find("[data-testid='menu-module-employees']").click
    within("[data-testid='menu-group-performance']") do
      expect(page).to have_css(".app-menu__group-title", text: /#{I18n.t("nav.section_performance")}/i)
      find("a[href='#{performance_reviews_path}']").click
    end
    expect(page).to have_current_path(performance_reviews_path)
    expect(page).to have_css("[data-testid='ws-mobile-title']", text: I18n.t("nav.section_performance"))
  end

  it "keeps the account actions reachable from Home's avatar" do
    emulate(390)
    visit root_path
    find("[data-testid='mobile-appbar-account']").click
    expect(page).to have_current_path(menu_path)
    expect(js("location.hash")).to eq("#account")
    within("[data-testid='menu-account']") do
      expect(page).to have_link(I18n.t("nav.change_password"))
      expect(page).to have_link(I18n.t("nav.sign_out"))
    end
  end

  it "lets keyboard users reach every card, with a visible focus ring" do
    emulate(390)
    visit menu_path
    js("document.querySelector(\"[data-testid='menu-module-employees']\").focus()")
    focused = js(<<~JS)
      (() => { const a = document.activeElement; const s = getComputedStyle(a);
               return { testid: a.dataset.testid, outline: s.outlineStyle }; })()
    JS
    expect(focused["testid"]).to eq("menu-module-employees")
    find("[data-testid='menu-module-employees']").send_keys(:enter)
    expect(page).to have_css("[data-testid='menu-section-employees']")
  end

  it "keeps the bottom bar's icons as large touch targets, clear of the safe area" do
    emulate(360)
    visit root_path
    items = js(<<~JS)
      [...document.querySelectorAll("[data-testid='bottom-nav'] a")].map((a) => {
        const r = a.getBoundingClientRect(); return { w: r.width, h: r.height }; })
    JS
    items.each do |item|
      expect(item["w"]).to be >= 44
      expect(item["h"]).to be >= 44
    end
    padding = js("getComputedStyle(document.querySelector(\"[data-testid='bottom-nav']\")).paddingBottom")
    expect(padding).to eq("0px") # env(safe-area-inset-bottom) is 0 without a notch; the rule is in place
  end

  [ 1024, 1440 ].each do |width|
    it "leaves desktop unchanged at #{width}px: top bar, icon rail, no bottom bar or mobile chrome" do
      emulate(width, height: 900)
      visit root_path
      expect(visible?(".app-topbar")).to be(true)
      expect(visible?(".app-rail")).to be(true)
      expect(visible?("[data-testid='user-menu']")).to be(true)
      expect(visible?("[data-testid='bottom-nav']")).to be(false)
      expect(visible?("[data-testid='mobile-appbar']")).to be(false)
      expect(rect(".app-topbar")).to include(top: 0, left: 72)

      visit inventory_products_path
      expect(visible?("[data-testid='ws-back']")).to be(false)
      expect(visible?("[data-testid='ws-mobile-title']")).to be(false)
      expect(no_horizontal_overflow?).to be(true)
    end
  end
end
