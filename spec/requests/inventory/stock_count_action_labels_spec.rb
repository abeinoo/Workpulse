require "rails_helper"

# The Stock Count sheet's action buttons (2026-11-29, labels only): "Save Count"
# keeps its plain save; "Save & Submit for Approval" is the existing
# save-then-complete action (name="save_and_complete"), which submits the count
# for approval. Cancel is unchanged. Both languages.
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

  it "has exactly the new English and Arabic labels" do
    expect(I18n.t("inventory.stock_counts.save_counts", locale: :en)).to eq("Save Count")
    expect(I18n.t("inventory.stock_counts.save_and_complete_action", locale: :en)).to eq("Save & Submit for Approval")
    expect(I18n.t("inventory.stock_counts.save_counts", locale: :ar)).to eq("حفظ الجرد")
    expect(I18n.t("inventory.stock_counts.save_and_complete_action", locale: :ar)).to eq("حفظ وإرسال للاعتماد")
  end

  { "en" => [ "Save Count", "Save & Submit for Approval", "Cancel" ],
    "ar" => [ "حفظ الجرد", "حفظ وإرسال للاعتماد", I18n.t("common.cancel", locale: :ar) ] }.each do |locale, (save, submit, cancel)|
    it "renders Save Count, Save & Submit for Approval and Cancel, in that order, on the count sheet (#{locale})" do
      counter.update!(preferred_locale: locale)
      count = start_count
      get edit_inventory_stock_count_path(count)
      expect(response).to have_http_status(:ok)
      expect(response.body).to match(/<html[^>]*dir="#{locale == 'ar' ? 'rtl' : 'ltr'}"/)

      buttons = actions.css("input[type='submit'], a.btn")
      expect(buttons.map { _1["value"] || _1.text.strip }).to eq([ save, submit, cancel ])
      expect(buttons[0]["name"]).to eq("commit")              # the plain save
      expect(buttons[1]["name"]).to eq("save_and_complete")   # the existing save-then-submit action
      expect(response.body).not_to include("حفظ الكميات", "حفظ واستكمال", "Save Counts", "Save &amp; Complete", "translation missing")
    end
  end

  it "keeps each button's action: Save Count only saves; Save & Submit for Approval saves and submits for approval" do
    count = start_count
    patch inventory_stock_count_path(count), params: item_params(count, 18).merge(commit: "Save Count")
    expect(response).to redirect_to(inventory_stock_count_path(count))
    expect(count.reload).to be_in_progress
    expect(count.items.first.counted_quantity).to eq(18)

    patch inventory_stock_count_path(count), params: item_params(count, 17).merge(save_and_complete: "Save & Submit for Approval")
    expect(response).to redirect_to(inventory_stock_count_path(count))
    expect(flash[:notice]).to eq(I18n.t("inventory.stock_counts.saved_and_completed"))
    expect(count.reload).to be_completed
    expect(count.items.first.counted_quantity).to eq(17)
  end
end
