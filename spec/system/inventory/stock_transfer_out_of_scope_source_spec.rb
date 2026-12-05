require "rails_helper"

# The transfer form in a real browser for a user whose Create Stock Transfers
# scope is the DESTINATION only (North Store): any active warehouse of the
# business may be the source (owner decision 2026-11-29), and its full stock
# figures — on hand, reserved, available to transfer — and the low-stock
# suggestions are shown for it (owner approval 2026-11-29), in English and Arabic.
RSpec.describe "Stock transfer form — a source outside the user's scope", type: :system do
  before { driven_by :selenium_chrome_headless_local }

  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:branch)  { create(:branch, business: business, name: "North", branch_type: "sales") }
  let!(:source)  { business.warehouses.create!(name: "Main Depot", kind: "central") } # outside the scope
  let!(:dest)    { business.warehouses.create!(name: "North Store", kind: "branch", branch: branch) }
  let!(:annex)   { business.warehouses.create!(name: "Annex", kind: "central") }
  let!(:shampoo) do
    business.products.create!(name: "Argan Shampoo", sku: "SH-1", initial_cost_price: 5, average_cost_price: 5)
            .tap { |p| p.product_barcodes.create!(barcode: "6281000011111", is_primary: true) }
  end
  let!(:soap) { business.products.create!(name: "Olive Soap", sku: "SO-1", initial_cost_price: 2, average_cost_price: 2) }
  let(:requester) do
    role = inventory_role!(business, name: "North requesters", permissions: %w[view_stock_transfers create_stock_transfers], warehouses: [ dest ])
    create(:user, business: business).tap { _1.update_column(:permission_role_id, role.id) }
  end

  before do
    [ [ shampoo, 10 ], [ soap, 40 ] ].each do |item, qty|
      InventoryMovement.create!(business: business, product: item, warehouse: source, direction: :in, reason: :opening_balance,
                                quantity: qty, unit_cost: 1, occurred_on: Date.new(2026, 1, 1))
    end
    # 3 Argan Shampoo reserved in Main Depot by another pending transfer.
    pending = business.stock_transfers.build(source_warehouse: source, destination_warehouse: annex, created_by: owner)
    pending.items.build(product: shampoo, quantity: 3)
    save_stock_transfer_in_status!(pending, :pending_approval, actor: owner)
    ProductWarehouseSetting.create!(product: soap, warehouse: dest, business: business, low_stock_level: 5, reorder_quantity: 12)
  end

  def lines = all("tr[data-stock-transfer-line]:not([hidden])")
  def scan(code)
    find("#barcode_scan").fill_in(with: code)
    find("#barcode_scan").send_keys(:enter)
  end

  def open_form(locale)
    requester.update!(preferred_locale: locale)
    sign_in requester
    visit new_inventory_stock_transfer_path
    expect(page).to have_css("html[dir='#{locale == 'ar' ? 'rtl' : 'ltr'}']")
    # The only destination the user may transfer into is the only, preselected choice.
    expect(find("select[name='stock_transfer[destination_warehouse_id]']").value).to eq(dest.id.to_s)
    select "Main Depot", from: "stock_transfer[source_warehouse_id]"
  end

  %w[en ar].each do |locale|
    it "shows the out-of-scope source's full figures and its low-stock suggestions (#{locale})" do
      open_form(locale)
      scan("6281000011111")
      expect(lines.first).to have_field(type: "number", with: "1")
      expect(lines.first).to have_css("[data-cell='source_on_hand']", text: "10")
      expect(lines.first).to have_css("[data-cell='source_reserved']", text: "3")
      expect(lines.first).to have_css("[data-cell='source_available']", text: "7")
      expect(lines.first).to have_css("[data-cell='destination_on_hand']", text: "0")

      lines.first.find("[data-quantity-field]").fill_in(with: "9")
      expect(lines.first).to have_css("[data-cell='warning']", text: "2", visible: true) # 9 requested, 7 available

      expect(find("[data-testid='replenishment-button']")).not_to be_disabled
      find("[data-testid='replenishment-button']").click
      within("[data-testid='replenishment-body']") do
        expect(page).to have_css("[data-replenishment-row]", count: 1)
        expect(page).to have_text("40") # Main Depot's available Olive Soap
        find("[data-replenishment-check]").check
      end
      find("[data-testid='replenishment-add']").click
      expect(page).to have_css("tr[data-stock-transfer-line]:not([hidden]) select[data-product-field] option[value='#{soap.id}']", visible: :all)
      expect(page).not_to have_text("translation missing")
    end
  end

  it "saves and submits the transfer from the out-of-scope source into the authorized destination" do
    open_form("en")
    scan("6281000011111")
    expect(lines.first).to have_css("[data-cell='source_available']", text: "7")
    accept_confirm { click_button I18n.t("inventory.stock_transfers.form.save_and_submit") }
    expect(page).to have_css("[data-testid='review-lines']", wait: 10)
    transfer = StockTransfer.where(business_id: business.id, created_by_id: requester.id).order(:id).last
    expect(transfer).to have_attributes(source_warehouse_id: source.id, destination_warehouse_id: dest.id)
    expect(transfer).to be_pending_approval
  end
end
