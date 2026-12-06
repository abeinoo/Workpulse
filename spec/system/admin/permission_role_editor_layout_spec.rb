require "rails_helper"

# Role Edit's two-panel editor (2026-12-06): the workspace's secondary
# navigation starts folded on the editor without changing the remembered
# preference, and the inventory module's tools (introduction, live summary,
# Set scope for several…) fold behind one line that keeps the live count and
# any missing scope in view.
RSpec.describe "Role Edit — editor layout", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Depot", kind: "central") }
  let!(:role)    { inventory_role!(business, name: "Clerks", permissions: %w[view_goods_receipts view_employees], warehouses: [ main ]) }

  def collapsed? = page.evaluate_script("document.documentElement.classList.contains('secondary-nav-collapsed')")
  def remembered = page.evaluate_script("localStorage.getItem('secondaryNav')")
  def summary_label(key, count) = I18n.t("admin.permission_roles.inventory_sections.summary.#{key}", count: count, total: 40)

  before do
    page.current_window.resize_to(1440, 900) # the secondary navigation is shown from 1280px
    sign_in owner
  end

  after { page.current_window.resize_to(1400, 1000) }

  it "folds the Administration navigation on the editor only, leaving the remembered preference alone" do
    visit admin_permission_roles_path
    expect(collapsed?).to be(false)

    visit edit_admin_permission_role_path(role)
    expect(collapsed?).to be(true)
    expect(find("[data-testid='secondary-nav-toggle']")["aria-expanded"]).to eq("false")
    expect(remembered).to be_nil

    find("[data-testid='secondary-nav-toggle']").click # the person can still unfold it here
    expect(collapsed?).to be(false)

    visit admin_permission_roles_path # other pages: as the person left it (expanded)
    expect(collapsed?).to be(false)
    expect(remembered).to be_nil
  end

  it "keeps a remembered collapsed rail collapsed everywhere" do
    visit admin_permission_roles_path
    find("[data-testid='secondary-nav-toggle']").click
    expect(remembered).to eq("collapsed")
    visit edit_admin_permission_role_path(role)
    expect(collapsed?).to be(true)
    visit admin_permission_roles_path
    expect(collapsed?).to be(true)
  end

  it "folds the inventory tools behind a line showing the live count and any missing scope" do
    visit edit_admin_permission_role_path(role)
    open_permission_area("inventory_goods_receiving")
    expect(page).to have_css("[data-testid='inventory-tools']:not([open])") # folded: every scope is set
    expect(page).to have_no_css("[data-testid='bulk-start']", visible: :visible)
    expect(find("[data-testid='inventory-tools-status']")).to have_text(summary_label(:enabled, 1))
    expect(page).to have_no_css("[data-testid='inventory-tools-warning']", visible: :visible)

    check "perm_create_goods_receipts", allow_label_click: true # granted with no scope yet
    expect(find("[data-testid='inventory-tools-status']")).to have_text(summary_label(:enabled, 2))
    expect(find("[data-testid='inventory-tools-warning']")).to have_text(summary_label(:warnings, 1))

    open_inventory_tools
    expect(page).to have_css("[data-testid='bulk-start']", visible: :visible)
    expect(page).to have_css("[data-testid='inventory-live-summary']", visible: :visible)
  end
end
