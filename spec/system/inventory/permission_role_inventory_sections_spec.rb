require "rails_helper"

# P6.1 (2026-11-28): the Role Edit section navigation in a browser — moving
# between sections, live counts and missing-scope warnings, search across
# sections, and Arabic (RTL) on a phone-sized screen. Display only.
RSpec.describe "Role Edit — inventory section navigation (browser)", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Depot", kind: "central") }
  let!(:role)    { inventory_role!(business, name: "Clerks", permissions: %w[view_goods_receipts], warehouses: [ main ]) }

  def nav_link(section) = find("[data-testid='section-nav-#{section}']")
  def nav_count(section) = find("[data-testid='section-nav-count-#{section}']")
  def nav_warning(section) = "[data-testid='section-nav-warning-#{section}']"

  before do
    sign_in owner
    visit edit_admin_permission_role_path(role)
  end

  it "shows a section from the sidebar, one at a time, and marks it current" do
    expect(page).to have_no_css("[data-testid='permission-card-approve_purchase_requests']", visible: :visible)
    nav_link(:purchasing).click
    expect(page).to have_css("#inventory_purchasing", visible: :visible)
    expect(page).to have_no_css("#inventory_goods_receiving", visible: :visible)
    expect(page).to have_css("[data-testid='permission-card-approve_purchase_requests']", visible: :visible)
    expect(nav_link(:purchasing)["aria-current"]).to eq("true")
    expect(nav_link(:access_catalogue)["aria-current"]).to be_nil
  end

  it "updates the section counts live and warns until a selected scoped permission has a scope" do
    expect(nav_count(:goods_receiving)).to have_text("1/5")
    expect(page).to have_no_css(nav_warning(:goods_receiving), visible: :visible)

    nav_link(:goods_receiving).click
    check "perm_create_goods_receipts", allow_label_click: true
    expect(nav_count(:goods_receiving)).to have_text("2/5")
    expect(page).to have_css(nav_warning(:goods_receiving), visible: :visible)
    expect(page).to have_no_css(nav_warning(:access_catalogue), visible: :visible) # view_goods_receipts still has its scope

    choose_warehouse_scope(:create_goods_receipts, "selected_warehouses") # P6.2: the shared picker
    expect(page).to have_css(nav_warning(:goods_receiving), visible: :visible) # Selected warehouses, none ticked
    choose_warehouse_scope(:create_goods_receipts, "selected_warehouses", warehouses: [ main ])
    expect(page).to have_no_css(nav_warning(:goods_receiving), visible: :visible)

    uncheck "perm_create_goods_receipts", allow_label_click: true
    expect(nav_count(:goods_receiving)).to have_text("1/5")
  end

  it "keeps the sections a search matches reachable, dims the rest, and restores them when cleared" do
    search = find("[data-permission-role-form-target='searchInput']")
    search.fill_in(with: "void_")
    expect(page).to have_css("[data-testid='permission-card-void_goods_receipts']", visible: :visible)
    expect(page).to have_css("[data-testid='permission-card-void_stock_issues']", visible: :visible)
    expect(nav_link(:goods_receiving)[:class]).to include("permission-section-nav__link--match")
    expect(nav_link(:stock_issues)[:class]).to include("permission-section-nav__link--match")
    expect(nav_link(:purchasing)["aria-disabled"]).to eq("true")

    nav_link(:stock_issues).click # leaves the search for that section (2026-12-06)
    expect(page).to have_css("#inventory_stock_issues", visible: :visible)
    expect(search.value).to eq("")
    expect(page).to have_no_css("#inventory_goods_receiving", visible: :visible)
    search.fill_in(with: "void_")

    search.fill_in(with: "")
    expect(nav_link(:purchasing)["aria-disabled"]).to be_nil
    expect(nav_link(:purchasing)[:class]).not_to include("permission-section-nav__link--no-match")
    expect(page).to have_no_css("[data-testid='unsaved-changes']", visible: :visible) # searching is not an edit
  end

  it "works in Arabic (RTL) on a phone-sized screen" do
    owner.update!(preferred_locale: "ar")
    page.current_window.resize_to(390, 844)
    visit edit_admin_permission_role_path(role)
    expect(page).to have_css("html[dir='rtl']")
    find("[data-testid='role-nav-toggle']").click # 2026-12-06: the sidebar folds behind a button on a phone
    expect(page).to have_css("[data-testid='inventory-section-nav']", visible: :visible)
    nav_link(:stock_transfers).click
    expect(page).to have_css("#inventory_stock_transfers", visible: :visible)
    expect(page).to have_no_css("[data-testid='inventory-section-nav']", visible: :visible) # folded again
    expect(page).to have_content(I18n.t("admin.permission_roles.inventory_sections.transfer_rules.both", locale: :ar))
    overflow = page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth + 1")
    expect(overflow).to be(false)
  ensure
    page.current_window.resize_to(1400, 1000)
  end
end
