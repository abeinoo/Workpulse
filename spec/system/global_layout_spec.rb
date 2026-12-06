require "rails_helper"

# Global layout in a real browser (PR 1, 2026-12-05): the window is the only
# scroller and every piece of chrome is fixed; the secondary rail collapses,
# gives its width back to the content and remembers that across Turbo visits
# and reloads; rail tooltips show on hover and keyboard focus; RTL mirrors it
# all. Below 1024px (since 2026-12-06) there is no top bar and no drawer: the
# bottom bar and its Menu screen navigate, section pages keep a compact header
# + tab strip, and nothing scrolls sideways.
# Widths via Chrome device emulation (as the other responsive system specs).
RSpec.describe "Global layout", type: :system do
  let(:business)    { create(:business) }
  let(:super_admin) { create(:user, :super_admin, business: business) }

  def emulate(width, height: 900)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
                                    width: width, height: height, deviceScaleFactor: 1, mobile: width < 768)
  end

  def js(script) = page.evaluate_script(script)

  def rect(selector)
    js(<<~JS)
      (() => { const r = document.querySelector(#{selector.to_json}).getBoundingClientRect();
               return { left: Math.round(r.left), right: Math.round(r.right), top: Math.round(r.top),
                        width: Math.round(r.width), height: Math.round(r.height) }; })()
    JS
      .symbolize_keys
  end

  def visible?(selector)
    js(<<~JS)
      (() => { const el = document.querySelector(#{selector.to_json});
               if (!el) return false;
               const s = getComputedStyle(el); const r = el.getBoundingClientRect();
               return s.display !== "none" && s.visibility !== "hidden" && r.width > 0 && r.height > 0; })()
    JS
  end

  # Makes the page tall enough to scroll, whatever the seed data.
  def make_page_tall
    js(%(document.querySelector("main").insertAdjacentHTML("beforeend", '<div data-test-spacer style="height:3000px"></div>')))
  end

  def no_horizontal_overflow?
    js("document.documentElement.scrollWidth <= document.documentElement.clientWidth")
  end

  # The collapse slides; measure only once the transition has finished.
  def settle_toggle
    expect(page).to have_no_css("html.secondary-nav-animating", wait: 3)
    Timeout.timeout(3) do
      sleep 0.05 until js(%([".ws__rail", ".ws__toggle", ".app-main"].every((s) => document.querySelector(s).getAnimations().length === 0)))
    end
  end

  before { sign_in super_admin }

  context "at 1440px, English" do
    before do
      emulate(1440)
      visit inventory_products_path
      js("localStorage.removeItem('secondaryNav'); document.documentElement.classList.remove('secondary-nav-collapsed')")
    end

    it "keeps the icon rail, top bar and secondary rail fixed while only the content scrolls" do
      expect(page).to have_css(".app-rail a.app-rail__item.is-active[data-testid='rail-inventory']")
      rail    = rect(".app-rail")
      topbar  = rect(".app-topbar")
      ws_rail = rect(".ws__rail")
      content = rect(".ws__content")

      expect(rail).to include(left: 0, top: 0, width: 72)
      expect(topbar).to include(left: 72, top: 0)
      expect(ws_rail).to include(left: 72, width: 212, top: topbar[:height])
      expect(content[:left]).to eq(284)

      make_page_tall
      js("window.scrollTo(0, 900)")
      expect(js("window.scrollY")).to be >= 800

      # Fixed chrome does not move. (Compare position, not width: a classic
      # scrollbar — Linux CI — appears once the page is tall and narrows the
      # viewport-wide top bar by its width, as it should.)
      pinned = ->(r) { r.slice(:left, :top, :height) }
      expect(pinned.(rect(".app-rail"))).to eq(pinned.(rail))
      expect(pinned.(rect(".app-topbar"))).to eq(pinned.(topbar))
      expect(pinned.(rect(".ws__rail"))).to eq(pinned.(ws_rail))
      expect(rect(".ws__rail")[:width]).to eq(ws_rail[:width])
      expect(rect(".ws__content")[:top]).to be < content[:top] - 700
      expect(no_horizontal_overflow?).to be(true)
    end

    it "collapses and expands the secondary rail, giving the content the full width" do
      toggle = find("[data-testid='secondary-nav-toggle']")
      expect(toggle["aria-expanded"]).to eq("true")

      toggle.click
      expect(page).to have_css("html.secondary-nav-collapsed")
      settle_toggle
      expect(visible?(".ws__rail")).to be(false)
      expect(rect(".ws__content")[:left]).to eq(72)
      expect(toggle["aria-expanded"]).to eq("false")
      expect(toggle["aria-label"]).to eq(I18n.t("nav.expand_secondary_nav", name: I18n.t("nav.inventory_workspace")))
      expect(js("document.getElementById('secondary-nav').inert")).to be(true)
      # Still reachable while the rail is hidden.
      expect(visible?("[data-testid='secondary-nav-toggle']")).to be(true)
      expect(rect("[data-testid='secondary-nav-toggle']")[:left]).to be_between(50, 72)

      toggle.click
      expect(page).to have_no_css("html.secondary-nav-collapsed")
      settle_toggle
      expect(visible?(".ws__rail")).to be(true)
      expect(rect(".ws__content")[:left]).to eq(284)
      expect(toggle["aria-expanded"]).to eq("true")
    end

    it "remembers the collapsed state across Turbo navigation and a full reload, keeping the selected page" do
      find("[data-testid='secondary-nav-toggle']").click
      expect(page).to have_css("html.secondary-nav-collapsed")
      settle_toggle

      find(".app-rail a[data-testid='rail-finance']").click
      expect(page).to have_css(".ws.ws--finance")
      expect(page).to have_css("html.secondary-nav-collapsed")
      expect(rect(".ws__content")[:left]).to eq(72)
      expect(find("[data-testid='secondary-nav-toggle']")["aria-expanded"]).to eq("false")

      visit current_path # full reload: the <head> bootstrap applies the state before paint
      expect(page).to have_css(".ws.ws--finance")
      expect(page).to have_css("html.secondary-nav-collapsed")
      expect(rect(".ws__content")[:left]).to eq(72)
      expect(page).to have_css(".app-rail a.is-active[data-testid='rail-finance']")

      find("[data-testid='secondary-nav-toggle']").click
      expect(page).to have_no_css("html.secondary-nav-collapsed")
      expect(js("localStorage.getItem('secondaryNav')")).to be_nil
    end

    it "shows the section name as a tooltip on hover and on keyboard focus" do
      item = find(".app-rail a[data-testid='rail-finance']")
      item.hover
      tip = find(".app-rail__tooltip", visible: true)
      expect(tip.text).to eq(I18n.t("nav.section_finance"))
      expect(rect(".app-rail__tooltip")[:left]).to be > rect(".app-rail")[:right]

      find(".app-topbar").hover
      expect(page).to have_no_css(".app-rail__tooltip", visible: true)

      js("document.querySelector(\".app-rail a[data-testid='rail-inventory']\").focus()")
      expect(find(".app-rail__tooltip", visible: true).text).to eq(I18n.t("nav.inventory_workspace"))
    end

    it "opens the user menu with the account actions, above the page" do
      find(".user-menu__trigger").click
      on_top = js(<<~JS)
        (() => { const p = document.querySelector(".user-menu__panel").getBoundingClientRect();
                 const hit = document.elementFromPoint(p.left + p.width / 2, p.top + p.height / 2);
                 return !!hit.closest(".user-menu__panel"); })()
      JS
      expect(on_top).to be(true)
      within(".user-menu__panel") do
        expect(page).to have_css(".lang-switcher")
        expect(page).to have_link(I18n.t("nav.change_password"))
        expect(page).to have_link(I18n.t("nav.sign_out"))
      end
    end

    it "gives Employees pages their own secondary rail" do
      find(".app-rail a[data-testid='rail-employees']").click
      expect(page).to have_css(".ws.ws--employees")
      expect(visible?(".ws__rail")).to be(true)
      expect(page).to have_css(".ws__rail a.is-active[href='#{admin_users_path}']")
    end
  end

  context "at 1440px, Arabic (RTL)" do
    before do
      super_admin.update!(preferred_locale: "ar")
      emulate(1440)
      visit inventory_products_path(locale: :ar)
      js("localStorage.removeItem('secondaryNav'); document.documentElement.classList.remove('secondary-nav-collapsed')")
    end

    it "mirrors the rails, the content offset, the collapse and the tooltips" do
      expect(page).to have_css("html[dir='rtl']")
      expect(rect(".app-rail")).to include(right: 1440, width: 72)
      expect(rect(".app-topbar")[:right]).to eq(1368)
      expect(rect(".ws__rail")).to include(right: 1368, width: 212)
      expect(rect(".ws__content")[:right]).to eq(1156)

      find(".app-rail a[data-testid='rail-finance']").hover
      expect(rect(".app-rail__tooltip")[:right]).to be < rect(".app-rail")[:left]

      find("[data-testid='secondary-nav-toggle']").click
      expect(page).to have_css("html.secondary-nav-collapsed")
      settle_toggle
      expect(visible?(".ws__rail")).to be(false)
      expect(rect(".ws__content")[:right]).to eq(1368)
      expect(no_horizontal_overflow?).to be(true)
    end
  end

  context "at 1024px" do
    # 1024–1279px: the icon rail plus the section tab strip — a 212px
    # secondary rail would leave tables less room than the old layout did.
    it "shows the icon rail and the tab strip without horizontal overflow" do
      emulate(1024)
      visit inventory_products_path
      expect(visible?(".app-rail")).to be(true)
      expect(visible?(".ws__rail")).to be(false)
      expect(visible?("[data-testid='secondary-nav-toggle']")).to be(false)
      expect(visible?(".ws__tabbar")).to be(true)
      expect(rect(".ws__content")[:left]).to eq(72)
      expect(no_horizontal_overflow?).to be(true)
    end
  end

  { 1280 => "en", 1300 => "ar" }.each do |width, locale|
    context "at #{width}px (#{locale})" do
      it "shows both rails, offsets the content and never scrolls sideways" do
        super_admin.update!(preferred_locale: locale)
        emulate(width)
        visit finance_expenses_path(locale: locale)
        js("localStorage.removeItem('secondaryNav'); document.documentElement.classList.remove('secondary-nav-collapsed')")
        expect(visible?(".app-rail")).to be(true)
        expect(visible?(".ws__rail")).to be(true)
        expect(visible?(".ws__tabbar")).to be(false)
        content = rect(".ws__content")
        if locale == "ar"
          expect(content[:right]).to eq(width - 284)
        else
          expect(content[:left]).to eq(284)
        end
        expect(no_horizontal_overflow?).to be(true)
      end
    end
  end

  [ 375, 390, 768 ].each do |width|
    context "at #{width}px" do
      it "has no top bar or drawer: a compact section header, the tab strip and the bottom bar — no rails, no sideways scroll" do
        emulate(width)
        visit inventory_products_path
        expect(visible?(".app-rail")).to be(false)
        expect(visible?(".ws__rail")).to be(false)
        expect(visible?("[data-testid='secondary-nav-toggle']")).to be(false)
        expect(visible?(".ws__tabbar")).to be(true)
        expect(visible?(".app-topbar")).to be(false)
        expect(page).to have_no_css(".sidebar, .app-topbar__menu, .sidebar-overlay")
        expect(visible?("[data-testid='bottom-nav']")).to be(true)
        # The section header opens the page right under the status bar.
        expect(rect(".ws__header")[:top]).to eq(0)
        expect(find("[data-testid='ws-mobile-title']").text).to eq(I18n.t("nav.inventory_workspace"))
        expect(no_horizontal_overflow?).to be(true)

        # The header scrolls away with the page; the bottom bar stays fixed.
        make_page_tall
        bar = rect("[data-testid='bottom-nav']")
        js("window.scrollTo(0, 900)")
        expect(rect(".ws__header")[:top]).to be < 0
        expect(rect("[data-testid='bottom-nav']")).to eq(bar)

        find("[data-testid='bottom-nav-menu']").click
        expect(page).to have_css("[data-testid='app-menu']")
        expect(page).to have_css("[data-testid='menu-module-inventory']", text: I18n.t("nav.inventory_workspace"))
      end
    end
  end

  # Attendance & Shifts and Performance are groups nested inside Employees (no
  # rail icon of their own): expandable in the secondary rail (open on their
  # own pages, collapsed elsewhere unless the user opened them), headed groups
  # on the Employees Menu screen (mobile).
  describe "Employees nested groups" do
    def rail_group(key) = %(.ws__rail details[data-testid="secondary-nav-group-#{key}"])
    def menu_group(key) = %([data-testid="menu-section-employees"] [data-testid="menu-group-#{key}"])

    [ [ 1440, "en" ], [ 1440, "ar" ] ].each do |width, locale|
      it "expands, navigates and remembers the nested group in the secondary rail at #{width}px (#{locale})" do
        super_admin.update!(preferred_locale: locale)
        emulate(width)
        visit payroll_periods_path(locale: locale)
        js("sessionStorage.clear(); localStorage.removeItem('secondaryNav'); document.documentElement.classList.remove('secondary-nav-collapsed')")
        visit payroll_periods_path(locale: locale)

        expect(page).to have_css(".app-rail a.is-active[data-testid='rail-employees']")
        expect(page).to have_no_css(".app-rail [data-testid='rail-attendance'], .app-rail [data-testid='rail-performance']")
        expect(page).to have_css("#{rail_group(:attendance)}:not([open])")
        expect(page).to have_no_css("#{rail_group(:attendance)} a[href='#{admin_shifts_path}']", visible: true)

        find("#{rail_group(:attendance)} > summary").click
        expect(page).to have_css("#{rail_group(:attendance)}[open] > summary[aria-expanded='true']")
        find("#{rail_group(:attendance)} a[href='#{admin_shifts_path}']").click

        expect(page).to have_css(".ws__rail a.is-active[href='#{admin_shifts_path}']")
        expect(page).to have_css("#{rail_group(:attendance)}[open]")
        expect(page).to have_css(".app-rail a.is-active[data-testid='rail-employees']")
        # The open group stays inside the rail, on the correct side in RTL.
        rail = rect(".ws__rail")
        group = rect(rail_group(:attendance))
        expect(group[:left]).to be >= rail[:left]
        expect(group[:right]).to be <= rail[:right]
        expect(no_horizontal_overflow?).to be(true)

        # Remembered when leaving the group; the other one stays collapsed.
        visit payroll_periods_path(locale: locale)
        expect(page).to have_css("#{rail_group(:attendance)}[open]")
        expect(page).to have_css("#{rail_group(:performance)}:not([open])")

        # The secondary rail still collapses and expands on these pages.
        find("[data-testid='secondary-nav-toggle']").click
        expect(page).to have_css("html.secondary-nav-collapsed")
        settle_toggle
        expect(visible?(".ws__rail")).to be(false)
        find("[data-testid='secondary-nav-toggle']").click
        expect(page).to have_no_css("html.secondary-nav-collapsed")
        settle_toggle
        expect(visible?(".ws__rail")).to be(true)
      end
    end

    it "reaches the nested groups through the Menu and lists the nested sections in More at 390px" do
      emulate(390)
      visit admin_shifts_path

      # Compact header: the nested group's title and a way back to the Employees screen.
      expect(find("[data-testid='ws-mobile-title']").text).to eq(I18n.t("nav.section_attendance_shifts"))
      find("[data-testid='ws-back']").click
      expect(page).to have_css("[data-testid='menu-section-employees']")
      expect(page).to have_css("#{menu_group(:attendance)} a[href='#{admin_shifts_path}']", visible: true)
      expect(page).to have_css("#{menu_group(:performance)} a[href='#{performance_reviews_path}']", visible: true)
      expect(no_horizontal_overflow?).to be(true)
      find("#{menu_group(:attendance)} a[href='#{admin_shifts_path}']").click
      expect(page).to have_current_path(admin_shifts_path)
      expect(page).to have_css(".ws__more-btn.is-active") # the new page has rendered

      find(".ws__more-btn").click
      expect(page).to have_css(".ws__more-menu .ws__more-heading", text: I18n.t("nav.section_attendance_shifts"))
      expect(page).to have_css(".ws__more-menu a.is-active[href='#{admin_shifts_path}']")
      menu = rect(".ws__more-menu")
      expect(menu[:top] + menu[:height]).to be <= 900
      expect(no_horizontal_overflow?).to be(true)
    end
  end
end
