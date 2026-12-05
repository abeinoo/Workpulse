require "rails_helper"

# The counting worksheet in the browser (2026-11-30): type a quantity and it is
# saved on its own — no Start Counting step, no Save button, no Recount
# action. Covers Enter / leaving the field, editing a saved quantity in the
# same field (only the latest is shown; earlier submissions kept on the
# server), the saving / saved / failed states, retry (including a response
# lost after the server stored the count — stored once), conflicts with
# another employee, search, leaving the page, and the submit-for-approval gate.
RSpec.describe "Stock count — direct entry with auto-save (browser)", type: :system do
  let(:business)  { create(:business) }
  let(:owner)     { create(:user, :owner, business: business) }
  let(:warehouse) { business.warehouses.create!(name: "Main") }
  let!(:shampoo)  { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10) }
  let!(:wax)      { business.products.create!(name: "Wax", sku: "WX-1", initial_cost_price: 2, average_cost_price: 2) }
  let!(:gel)      { business.products.create!(name: "Gel", sku: "GL-1", initial_cost_price: 3, average_cost_price: 3) }

  let!(:count) do
    r = business.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
    r.items.build(product: shampoo, quantity: 20, unit_cost: 10)
    r.items.build(product: wax, quantity: 7, unit_cost: 2)
    r.items.build(product: gel, quantity: 4, unit_cost: 3)
    Inventory::GoodsReceiptPoster.new(r).call
    Inventory::StockCountCreator.new(actor: owner, warehouse_id: warehouse.id, counted_on: Date.current).call.count
  end

  before do
    sign_in owner
    visit edit_inventory_stock_count_path(count)
  end

  def row_css(sku) = "tr[data-line-row][data-sku='#{sku}']"
  def row_for(sku) = find(row_css(sku))
  def field(sku) = row_for(sku).find("input[data-quantity-field]")
  def expect_state(sku, state) = expect(page).to have_css("#{row_css(sku)}[data-save-state='#{state}']")
  def item(product) = count.items.reload.find_by!(product: product)
  def block_fetch!(mode)
    page.execute_script(<<~JS)
      window.__fetch = window.__fetch || window.fetch
      window.fetch = #{mode == :offline ? "() => Promise.reject(new TypeError('offline'))" : "(...a) => window.__fetch(...a).then(() => { throw new TypeError('lost') })"}
    JS
  end
  def restore_fetch! = page.execute_script("if (window.__fetch) window.fetch = window.__fetch")

  it "has no Start Counting step and no Save button" do
    expect(page).not_to have_text(/start counting/i)
    expect(page).not_to have_css("input[type='submit'][name='commit']")
    expect(page).to have_css(row_css("SH-1"))
  end

  it "saves a quantity on Enter with the server's baseline, shows Saved, and moves to the next product" do
    field("SH-1").fill_in(with: "18")
    expect(row_for("SH-1")).to have_css("[data-save-status]", text: /#{I18n.t("inventory.stock_counts.autosave.unsaved")}/i)
    expect(row_for("SH-1")).not_to have_button(I18n.t("inventory.stock_counts.autosave.retry"))     # only after a failure
    field("SH-1").send_keys(:enter)

    expect_state("SH-1", "saved")
    expect(row_for("SH-1")).to have_text(/#{Regexp.escape(owner.full_name)}/i)
    expect(row_for("SH-1")).not_to have_button                                            # no Recount, no Save
    expect(field("SH-1")).not_to be_readonly                                              # still editable
    expect(row_for("SH-1").find("[data-difference]")).to have_text("-2")
    expect(item(shampoo)).to have_attributes(counted_quantity: 18, system_quantity: 20, difference: -2, quantity_source: "physical")
    expect(StockCountSubmission.where(product: shampoo).pluck(:submitted_by_id, :source)).to eq([ [ owner.id, "screen" ] ])
    expect(count.reload).to be_in_progress
    expect(page).to have_current_path(edit_inventory_stock_count_path(count))            # no form submit
    expect(page.evaluate_script("document.activeElement.closest('tr')?.dataset.sku")).not_to eq("SH-1")
  end

  it "saves when the person leaves the field, and counts progress from saved rows" do
    field("WX-1").fill_in(with: "7")
    field("GL-1").click                                                                   # leaving WX-1
    expect_state("WX-1", "saved")
    expect(item(wax)).to have_attributes(counted_quantity: 7, difference: 0)
    expect(find("[data-count-sheet-target='counted']")).to have_text("1")
  end

  it "never saves a blank" do
    field("WX-1").fill_in(with: "")
    field("GL-1").click
    expect(StockCountSubmission.count).to eq(0)
    expect(item(wax).counted_quantity).to be_nil
  end

  it "shows a refused quantity as Not saved with the server's message, and saves once corrected" do
    field("WX-1").fill_in(with: "2.5")
    field("WX-1").send_keys(:enter)
    expect_state("WX-1", "failed")
    expect(row_for("WX-1")).to have_text("WX-1")                                         # the message names the product
    expect(row_for("WX-1")).not_to have_text(I18n.t("inventory.stock_counts.autosave.saved"))
    expect(StockCountSubmission.count).to eq(0)

    field("WX-1").fill_in(with: "2")
    field("WX-1").send_keys(:enter)
    expect_state("WX-1", "saved")
    expect(item(wax).counted_quantity).to eq(2)
  end

  it "keeps an unreachable save as failed, and Retry stores it once" do
    block_fetch!(:offline)
    field("WX-1").fill_in(with: "6")
    field("WX-1").send_keys(:enter)
    expect_state("WX-1", "failed")
    expect(row_for("WX-1")).to have_text(I18n.t("inventory.stock_counts.autosave.offline"))
    expect(row_for("WX-1")).to have_button(I18n.t("inventory.stock_counts.autosave.retry"))

    restore_fetch!
    within(row_for("WX-1")) { click_button I18n.t("inventory.stock_counts.autosave.retry") }
    expect_state("WX-1", "saved")
    expect(StockCountSubmission.where(product: wax).count).to eq(1)
  end

  it "a retry after a lost response (stored on the server) is not recorded twice" do
    block_fetch!(:lost)
    field("WX-1").fill_in(with: "6")
    field("WX-1").send_keys(:enter)
    expect_state("WX-1", "failed")                                                        # the browser never saw the answer
    expect(StockCountSubmission.where(product: wax).count).to eq(1)                       # … but the server stored it

    restore_fetch!
    within(row_for("WX-1")) { click_button I18n.t("inventory.stock_counts.autosave.retry") }
    expect_state("WX-1", "saved")
    expect(StockCountSubmission.where(product: wax).count).to eq(1)                       # same request id → replayed
    expect(AuditLog.where(auditable: count, action: "count_item").count).to eq(1)
  end

  it "editing a saved quantity saves it as the new count; only the latest is shown, earlier ones kept internally" do
    field("SH-1").fill_in(with: "30")
    field("SH-1").send_keys(:enter)
    expect_state("SH-1", "saved")
    expect(field("SH-1").value).to eq("30")

    field("SH-1").fill_in(with: "28")                                                     # the same field, no Recount
    field("SH-1").send_keys(:enter)
    expect(page).to have_css("#{row_css('SH-1')}[data-save-state='saved'][data-revision='2']")
    expect(field("SH-1").value).to eq("28")
    expect(row_for("SH-1").find("[data-difference]")).to have_text("+8")
    expect(row_for("SH-1").all("input[data-quantity-field], input[type='number']").map(&:value)).to eq([ "28" ])  # one quantity, the latest
    expect(page).not_to have_css("[data-recount-reason], [data-recount-panel]")
    expect(item(shampoo).submissions.pluck(:revision, :kind, :counted_quantity)).to eq([ [ 1, "count", 30 ], [ 2, "recount", 28 ] ])

    visit edit_inventory_stock_count_path(count)                                          # reload: still only 28
    expect(field("SH-1").value).to eq("28")

    visit inventory_stock_count_path(count)                                               # review: only the latest
    cells = find("tr", text: "SH-1").all("td").map { _1.text.squish }
    expect(cells[3]).to eq("28")                                                          # counted: the latest only
    expect(cells[4]).to eq("+8")
    expect(cells[5]).to include(I18n.t("inventory.stock_counts.count_history.counted_by", by: owner.full_name))
    expect(page).not_to have_css("[data-count-history]")
    expect(page).not_to have_css("table details")                                         # no history list in the worksheet
  end

  it "re-committing an unchanged saved value sends nothing" do
    field("SH-1").fill_in(with: "30")
    field("SH-1").send_keys(:enter)
    expect_state("SH-1", "saved")
    field("SH-1").click
    field("SH-1").send_keys(:enter)
    field("WX-1").click
    expect_state("SH-1", "saved")
    expect(StockCountSubmission.where(product: shampoo).count).to eq(1)
  end

  it "clearing a saved quantity never clears the count; the field shows the latest saved value again" do
    field("SH-1").fill_in(with: "30")
    field("SH-1").send_keys(:enter)
    expect_state("SH-1", "saved")
    field("SH-1").native.clear                                                            # WebDriver clear: input + change, like deleting it
    field("WX-1").click
    expect(page).to have_field(field("SH-1")[:name], with: "30")
    expect(item(shampoo).counted_quantity).to eq(30)
    expect(StockCountSubmission.where(product: shampoo).count).to eq(1)
  end

  it "shows another employee's stored count when the product was counted meanwhile" do
    colleague = user_with_stock_permissions(business, :view_stock_count_reports, :manage_stock_counts, name: "Colleague")
    Inventory::StockCountSubmitter.new(stock_count_id: count.id, actor: colleague, item_id: item(gel).id, counted_quantity: "4").call

    field("GL-1").fill_in(with: "3")
    field("GL-1").send_keys(:enter)
    expect_state("GL-1", "conflict")
    expect(field("GL-1").value).to eq("4")                                                # the stored (latest) count
    expect(row_for("GL-1")).to have_text(I18n.t("inventory.stock_counts.autosave.conflict_entry", value: "3"))
    expect(item(gel).counted_quantity).to eq(4)
  end

  it "saves a scanned product the session did not preload (the server adds its row)" do
    late = business.products.create!(name: "Late Serum", sku: "LS-1", initial_cost_price: 5, average_cost_price: 5)
    late.product_barcodes.create!(barcode: "9990001", barcode_type: "manufacturer", is_primary: true)
    scanner = find("[data-barcode-scanner-target='input']")
    scanner.fill_in(with: "9990001")
    scanner.send_keys(:enter)
    expect(page).to have_css(row_css("LS-1"))
    field("LS-1").fill_in(with: "2")
    field("LS-1").send_keys(:enter)
    expect_state("LS-1", "saved")
    expect(count.items.reload.find_by!(product: late)).to have_attributes(counted_quantity: 2, system_quantity: 0,
                                                                            quantity_source: "physical")
    expect(page.evaluate_script("document.activeElement === document.querySelector(\"[data-barcode-scanner-target='input']\")"))
      .to be(true)                                                            # Enter after a scan → back to the scanner
  end

  it "searches products by name, SKU or barcode" do
    find("[data-count-sheet-target='search']").fill_in(with: "wax")
    expect(page).to have_css(row_css("WX-1"), visible: true)
    expect(page).not_to have_css(row_css("SH-1"), visible: true)
  end

  it "saves a typed quantity before leaving the page" do
    field("WX-1").fill_in(with: "5")
    # The link sits below the fold; scrolled to the bottom edge (WebDriver's
    # default) it can land under the fixed PWA install banner, which then
    # takes the click. Bring it to the middle of the viewport first.
    link = find_link(I18n.t("inventory.stock_counts.back_to_count"))
    scroll_to(link, align: :center)
    link.click
    expect(page).to have_current_path(inventory_stock_count_path(count))
    expect(item(wax).counted_quantity).to eq(5)
  end

  it "refuses to submit for approval while a quantity is not saved, then submits once it is" do
    block_fetch!(:offline)
    field("WX-1").fill_in(with: "6")
    click_button I18n.t("inventory.stock_counts.save_and_complete_action")
    expect(page).to have_text(I18n.t("inventory.stock_counts.autosave.complete_blocked", count: 1))
    expect(count.reload).to be_in_progress.or be_draft

    restore_fetch!
    accept_confirm { click_button I18n.t("inventory.stock_counts.save_and_complete_action") }
    expect(page).to have_text(I18n.t("inventory.stock_counts.saved_and_completed"))
    expect(count.reload).to be_completed
    expect(item(wax).counted_quantity).to eq(6)
  end
end
