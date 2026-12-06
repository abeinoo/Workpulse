require "rails_helper"

# The "Excluded here (n)" entry point in a real browser: from a branch
# product manager's fixed branch page to the excluded list, Include again
# (confirmed), back on the list with the notice, and the product listed again
# — in English (LTR) and Arabic (RTL).
RSpec.describe "Products excluded from a branch — Include again", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:branch_a) do
    business.warehouses.create!(name: "Branch A", kind: "branch",
                                branch: create(:branch, business: business, name: "A branch", branch_type: "sales"))
  end
  let!(:soap)  { business.products.create!(name: "Soap", sku: "SOAP-1", initial_cost_price: 2, average_cost_price: 2) }
  let!(:towel) { business.products.create!(name: "Towel", sku: "TWL-1", initial_cost_price: 5, average_cost_price: 5) }

  let(:manager) do
    user_with_stock_permissions(business, :view_products, :manage_products).tap do |user|
      assign_warehouse!(user, branch_a)
      grant_optional_scope!(user, :manage_products, warehouses: [ branch_a ])
    end
  end

  before do
    expect(Inventory::ProductAvailabilityManager.new(actor: owner).exclude(product_id: soap.id, warehouse_id: branch_a.id)).to be_ok
  end

  { "en" => "ltr", "ar" => "rtl" }.each do |locale, dir|
    it "reaches the excluded list and includes a product again (#{locale.upcase} #{dir.upcase})" do
      manager.update!(preferred_locale: locale)
      sign_in manager
      visit inventory_products_path
      expect(page).to have_css("html[dir='#{dir}']")
      expect(page).to have_css(".product-cell__name", text: "Towel")
      expect(page).to have_no_css(".product-cell__name", text: "Soap")

      t = ->(key, **args) { I18n.t(key, locale: locale, **args) }
      click_link t.call("inventory.products.index.warehouse_context.excluded_link", count: 1)

      expect(page).to have_css("h1", text: t.call("inventory.products.excluded.title", warehouse: "Branch A"))
      expect(page).to have_css("[data-testid='excluded-row-#{soap.id}']")
      accept_confirm(t.call("inventory.products.excluded.include_confirm", product: "Soap", warehouse: "Branch A")) do
        find("[data-testid='include-#{soap.id}']").click
      end

      expect(page).to have_content(t.call("product_availability.flash.included", product: "Soap", warehouse: "Branch A"))
      expect(page).to have_css("[data-testid='excluded-empty']")
      expect(ProductWarehouseSetting.find_by(product: soap, warehouse: branch_a)).to be_status_active

      click_link t.call("inventory.products.excluded.back")
      expect(page).to have_css(".product-cell__name", text: "Soap")
      expect(page).to have_link(t.call("inventory.products.index.warehouse_context.excluded_link", count: 0))
    end
  end
end
