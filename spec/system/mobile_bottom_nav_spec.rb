require "rails_helper"

# Mobile bottom navigation in a real browser (2026-12-05): icons only, no
# Payroll or Administration (since 2026-12-06 the grid icon at the end opens
# the Menu, which holds them), items sharing the width evenly with centred icons,
# the active item in the accent colour, mirrored in Arabic, fixed to the
# bottom, never clipped and never scrolling sideways.
RSpec.describe "Mobile bottom navigation", type: :system do
  let(:business) { create(:business) }
  let(:owner)    { create(:user, :owner, business: business) }

  def emulate(width, height: 800)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride",
                                    width: width, height: height, deviceScaleFactor: 1, mobile: width < 768)
  end

  def js(script) = page.evaluate_script(script)

  # Geometry of the nav, its items and their icons, plus the colours.
  def measure
    js(<<~JS).deep_symbolize_keys
      (() => {
        const box = (el) => { const r = el.getBoundingClientRect();
          return { left: r.left, right: r.right, top: r.top, bottom: r.bottom, width: r.width, height: r.height }; };
        const nav = document.querySelector("[data-testid='bottom-nav']");
        const items = [...nav.querySelectorAll("a.bottom-nav__item")];
        const probe = document.createElement("span");
        probe.style.color = "var(--accent)"; document.body.appendChild(probe);
        const accent = getComputedStyle(probe).color; probe.remove();
        return {
          nav: box(nav), viewport: document.documentElement.clientWidth, innerHeight: window.innerHeight,
          visible: getComputedStyle(nav).display !== "none", text: nav.innerText.trim(), accent: accent,
          scrollOverflow: document.documentElement.scrollWidth > document.documentElement.clientWidth,
          navOverflow: nav.scrollWidth > nav.clientWidth,
          items: items.map((a) => ({ href: a.getAttribute("href"), box: box(a), icon: box(a.querySelector("svg")),
                                     active: a.classList.contains("is-active"), color: getComputedStyle(a).color }))
        };
      })()
    JS
  end

  { "en" => :ltr, "ar" => :rtl }.each do |locale, direction|
    [ 320, 375, 390, 768 ].each do |width|
      it "shows evenly spread, centred, label-free icons at #{width}px (#{locale})" do
        owner.update!(preferred_locale: locale)
        sign_in owner
        emulate(width)
        visit adjustments_path(locale: locale)
        expect(page).to have_css("html[dir='#{direction}']")
        expect(page).to have_css("[data-testid='bottom-nav'] a.is-active[href='#{adjustments_path}']")

        m = measure
        expect(m[:visible]).to be(true)
        expect(m[:text]).to eq("")

        # Payroll and Administration are gone; the four remaining items stay in
        # order, then the grid icon that opens the Menu.
        expect(m[:items].map { |i| i[:href] })
          .to eq([ root_path, attendance_records_path, employee_requests_path, adjustments_path, menu_path ])

        # Fixed to the bottom, full width, no sideways scroll.
        expect(m[:nav][:bottom]).to be_within(1).of(m[:innerHeight])
        expect(m[:nav][:left]).to be_within(1).of(0)
        expect(m[:nav][:width]).to be_within(1).of(m[:viewport])
        expect(m[:scrollOverflow]).to be(false)
        expect(m[:navOverflow]).to be(false)

        share = m[:nav][:width] / m[:items].size
        m[:items].each do |item|
          # Even distribution.
          expect(item[:box][:width]).to be_within(1).of(share)
          # Icon centred both ways and never clipped.
          expect((item[:icon][:left] + item[:icon][:right]) / 2).to be_within(1).of((item[:box][:left] + item[:box][:right]) / 2)
          expect((item[:icon][:top] + item[:icon][:bottom]) / 2).to be_within(1).of((item[:box][:top] + item[:box][:bottom]) / 2)
          expect(item[:icon][:width]).to be_within(0.5).of(24)
          expect(item[:icon][:left]).to be >= item[:box][:left]
          expect(item[:icon][:right]).to be <= item[:box][:right]
          expect(item[:icon][:top]).to be >= m[:nav][:top]
          expect(item[:icon][:bottom]).to be <= m[:nav][:bottom]
        end

        # Active item in the accent colour; the rest are not.
        active, others = m[:items].partition { |i| i[:active] }
        expect(active.map { |i| i[:href] }).to eq([ adjustments_path ])
        active = active.first
        expect(active[:color]).to eq(m[:accent])
        others.each { |i| expect(i[:color]).not_to eq(m[:accent]) }

        # Reading order follows the page direction: Home starts the row.
        lefts = m[:items].map { |i| i[:box][:left] }
        expect(lefts).to eq(direction == :ltr ? lefts.sort : lefts.sort.reverse)
      end
    end
  end

  it "is hidden on desktop widths" do
    sign_in owner
    emulate(1280)
    visit root_path
    expect(page).to have_no_css("[data-testid='bottom-nav']", visible: :visible)
  end
end
