require "rails_helper"

# The transfer form's "Get Low-Stock Products" modal with a long list: the card
# stays inside the viewport, its header and footer stay visible, and only the
# product table scrolls (sticky column headings), so the first, a middle and the
# last product can all be reached — by scrolling the list, the mouse wheel or
# Tab — and selected. Layout only: the rows and figures come from the server unchanged.
RSpec.describe "Stock transfer low-stock modal scrolling", type: :system do
  def rows_count = 120

  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:branch)  { create(:branch, business: business, name: "North", branch_type: "sales") }
  let!(:source)  { business.warehouses.create!(name: "Main Depot", kind: "central") }
  let!(:dest)    { business.warehouses.create!(name: "North Store", kind: "branch", branch: branch) }
  let!(:products) do
    (1..rows_count).map do |i|
      business.products.create!(name: format("Item %03d", i), sku: format("IT-%03d", i), initial_cost_price: 1, average_cost_price: 1).tap do |p|
        InventoryMovement.create!(business: business, product: p, warehouse: source, direction: :in, reason: :opening_balance,
                                  quantity: 50, unit_cost: 1, occurred_on: Date.new(2026, 1, 1))
        ProductWarehouseSetting.create!(product: p, warehouse: dest, business: business, low_stock_level: 5, reorder_quantity: 3)
      end
    end
  end

  after { page.current_window.resize_to(1400, 1000) }

  def open_modal
    sign_in owner
    visit new_inventory_stock_transfer_path
    select "Main Depot", from: "stock_transfer[source_warehouse_id]"
    select "North Store — North", from: "stock_transfer[destination_warehouse_id]"
    find("[data-testid='replenishment-button']").click
    expect(page).to have_css("[data-replenishment-row]", count: rows_count, visible: :all)
  end

  # Geometry of the modal, measured in the browser (rects relative to the viewport).
  def geometry
    page.evaluate_script(<<~JS)
      (() => {
        const card = document.querySelector(".stf__modal");
        const scroller = card.querySelector(".lsp__scroll");
        const r = (el) => { const b = el.getBoundingClientRect(); return { top: b.top, bottom: b.bottom }; };
        return {
          viewport: window.innerHeight,
          card: r(card), cardOverflow: card.scrollHeight - card.clientHeight,
          header: r(card.querySelector(".lsp__header")), footer: r(card.querySelector(".lsp__footer")),
          scroller: r(scroller), scrollable: scroller.scrollHeight - scroller.clientHeight,
          scrollTop: scroller.scrollTop, pageY: window.scrollY
        };
      })()
    JS
  end

  def scroll_list_to(position)
    page.execute_script(<<~JS)
      const s = document.querySelector(".stf__modal .lsp__scroll");
      s.scrollTop = #{position == :end ? 's.scrollHeight' : position};
    JS
  end

  # Scrolls ONLY the list (never the card or the page) until row `index`'s
  # checkbox is just below the sticky headings — or as far as the list allows.
  def scroll_list_to_row(index)
    page.execute_script(<<~JS, index)
      const s = document.querySelector(".stf__modal .lsp__scroll");
      const box = s.querySelectorAll("[data-replenishment-check]")[arguments[0]];
      s.scrollTop += box.getBoundingClientRect().top - s.getBoundingClientRect().top - s.clientHeight / 3;
    JS
  end

  # The element is the topmost one at a point inside it (a few px from its
  # start edge, clear of the overlay scrollbar drawn over the list's end edge):
  # visible inside the list, not clipped by the card nor covered by the footer.
  def reachable?(index, selector = "[data-replenishment-check]")
    page.evaluate_script(<<~JS)
      (() => {
        const el = document.querySelectorAll(".stf__modal #{selector}")[#{index}];
        const b = el.getBoundingClientRect();
        return document.elementFromPoint(b.left + 3, b.top + b.height / 2) === el;
      })()
    JS
  end

  # A real click, a few px in from the checkbox's start edge (the same point
  # reachable? hit-tests — the phone card layout puts the box under the overlay
  # scrollbar strip); offsets are from the centre (w3c_click_offset).
  def check_row(index)
    box = all("[data-replenishment-check]")[index]
    box.click(x: -5, y: 0)
    expect(box).to be_checked
  end

  shared_examples "a scrollable modal" do
    it "fits the viewport and scrolls only the product list, keeping header and footer visible" do
      g = geometry
      expect(g["card"]["top"]).to be >= 0
      expect(g["card"]["bottom"]).to be <= g["viewport"]
      expect(g["cardOverflow"]).to be <= 1           # nothing clipped inside the card
      expect(g["scrollable"]).to be > 0               # the list itself is the scroller
      expect(g["header"]["top"]).to be >= g["card"]["top"]
      expect(g["footer"]["bottom"]).to be <= g["card"]["bottom"] + 1
      expect(g["scroller"]["bottom"]).to be <= g["footer"]["top"] + 1
      expect(page).to have_css("[data-testid='replenishment-add']", visible: true)
    end

    it "reaches and selects the first, a middle and the last product" do
      expect(reachable?(0)).to be(true)
      check_row(0)

      middle = rows_count / 2
      scroll_list_to_row(middle)
      expect(reachable?(middle)).to be(true)
      check_row(middle)

      scroll_list_to_row(rows_count - 1)
      expect(reachable?(rows_count - 1)).to be(true)
      expect(geometry["footer"]["bottom"]).to be <= geometry["viewport"]
      check_row(rows_count - 1)

      find("[data-testid='replenishment-add']").click
      expect(page).to have_no_css(".stf__modal", visible: true)
      chosen = all("tr[data-stock-transfer-line]:not([hidden]) select[data-product-field]", visible: :all).map(&:value)
      expect(chosen).to include(products[0].id.to_s, products[middle].id.to_s, products[rows_count - 1].id.to_s)
    end

    it "scrolls the list with the mouse wheel without moving the page behind" do
      before = geometry
      scroller = find(".stf__modal .lsp__scroll")
      origin = Selenium::WebDriver::WheelActions::ScrollOrigin.element(scroller.native)
      page.driver.browser.action.scroll_from(origin, 0, 600).perform
      after = geometry
      expect(after["scrollTop"]).to be > before["scrollTop"]
      expect(after["pageY"]).to eq(before["pageY"])

      scroll_list_to(:end)
      page.driver.browser.action.scroll_from(origin, 0, 600).perform # past the end: contained
      expect(geometry["pageY"]).to eq(before["pageY"])
    end

    it "scrolls a row into view when Tab moves focus to it" do
      # Focus the next-to-last row's quantity WITHOUT scrolling, then press Tab:
      # the browser must scroll the list to the last row's checkbox.
      page.execute_script(<<~JS, rows_count - 2)
        document.querySelectorAll(".stf__modal [data-replenishment-quantity]")[arguments[0]].focus({ preventScroll: true });
      JS
      expect(geometry["scrollTop"]).to eq(0)
      page.driver.browser.action.send_keys(:tab).perform
      focused_last = page.evaluate_script(<<~JS, rows_count - 1)
        document.activeElement === document.querySelectorAll(".stf__modal [data-replenishment-check]")[arguments[0]]
      JS
      expect(focused_last).to be(true)
      expect(geometry["scrollTop"]).to be > 0
      expect(reachable?(rows_count - 1)).to be(true)
    end
  end

  context "on a desktop viewport" do
    before { open_modal }

    it_behaves_like "a scrollable modal"

    it "keeps the column headings pinned while the list scrolls" do
      scroll_list_to(geometry["scrollable"] / 2)
      heading_top = page.evaluate_script('document.querySelector(".stf__modal .lsp__table thead th").getBoundingClientRect().top')
      expect(heading_top).to be_within(2).of(geometry["scroller"]["top"])
    end
  end

  context "on a short laptop viewport" do
    before do
      page.current_window.resize_to(1280, 600)
      open_modal
    end

    it_behaves_like "a scrollable modal"
  end

  context "on a phone viewport" do
    before do
      page.current_window.resize_to(390, 700)
      open_modal
    end

    it_behaves_like "a scrollable modal"
  end
end
