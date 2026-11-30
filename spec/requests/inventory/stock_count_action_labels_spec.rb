require "rails_helper"

# The Stock Count sheet's action buttons. Quantities are saved automatically
# per product (2026-11-30 — Inventory::StockCountSubmitter), so the sheet has no
# "Save Count" button any more: "Save & Submit for Approval" is the existing
# save-then-complete action (name="save_and_complete") — it re-sends the sheet
# (anything auto-save missed) and submits the count for approval — and "Back
# to count" leaves (nothing is discarded). A plain sheet PATCH still saves (the
# no-JavaScript fallback). Both languages.
RSpec.describe "Stock count action button labels", type: :request do
  let(:business) { create(:business) }
  let!(:warehouse) { business.warehouses.create!(name: "Main") }
  let!(:product) { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10) }
  let(:counter) do
    role = inventory_role!(business, name: "Counter", permissions: %w[view_stock_count_reports manage_stock_counts])
    create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
  end

  before do
    r = business.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
    r.items.build(product: product, quantity: 20, unit_cost: 10)
    Inventory::GoodsReceiptPoster.new(r).call
  end

  def start_count
    sign_in counter
    post inventory_stock_counts_path, params: { stock_count: { warehouse_id: warehouse.id, counted_on: Date.current } }
    business.stock_counts.order(:id).last
  end

  def actions = Nokogiri::HTML(response.body).at_css("form[data-controller~='count-sheet'] .form-actions")
  def item_params(count, qty) = { stock_count: { items_attributes: { "0" => { id: count.items.first.id, product_id: product.id, counted_quantity: qty } } } }

  it "has exactly the English and Arabic labels" do
    expect(I18n.t("inventory.stock_counts.save_and_complete_action", locale: :en)).to eq("Save & Submit for Approval")
    expect(I18n.t("inventory.stock_counts.save_and_complete_action", locale: :ar)).to eq("حفظ وإرسال للاعتماد")
    expect(I18n.t("inventory.stock_counts.back_to_count", locale: :en)).to eq("Back to count")
    expect(I18n.t("inventory.stock_counts.back_to_count", locale: :ar)).to eq("العودة إلى الجرد")
  end

  { "en" => [ "Save & Submit for Approval", "Back to count" ],
    "ar" => [ "حفظ وإرسال للاعتماد", "العودة إلى الجرد" ] }.each do |locale, (submit, back)|
    it "renders Save & Submit for Approval and Back to count, in that order, with no Save button (#{locale})" do
      counter.update!(preferred_locale: locale)
      count = start_count
      get edit_inventory_stock_count_path(count)
      expect(response).to have_http_status(:ok)
      expect(response.body).to match(/<html[^>]*dir="#{locale == 'ar' ? 'rtl' : 'ltr'}"/)

      buttons = actions.css("input[type='submit'], a.btn")
      expect(buttons.map { _1["value"] || _1.text.strip }).to eq([ submit, back ])
      expect(buttons[0]["name"]).to eq("save_and_complete")   # the existing save-then-submit action
      expect(actions.css("input[name='commit']")).to be_empty # no global Save button
      expect(response.body).not_to include("حفظ الكميات", "حفظ واستكمال", "Save Counts", "Save &amp; Complete", "translation missing")
    end
  end

  it "keeps each action: a plain sheet save only saves; Save & Submit for Approval saves and submits for approval" do
    count = start_count
    patch inventory_stock_count_path(count), params: item_params(count, 18)
    expect(response).to redirect_to(inventory_stock_count_path(count))
    expect(count.reload).to be_in_progress
    expect(count.items.first.counted_quantity).to eq(18)

    patch inventory_stock_count_path(count), params: item_params(count, 18).merge(save_and_complete: "Save & Submit for Approval")
    expect(response).to redirect_to(inventory_stock_count_path(count))
    expect(flash[:notice]).to eq(I18n.t("inventory.stock_counts.saved_and_completed"))
    expect(count.reload).to be_completed
    expect(count.items.first.counted_quantity).to eq(18)
  end
end
