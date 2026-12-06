require "rails_helper"

# P6.3 (2026-11-29): the live inventory summary follows the form as it is now
# — ticks, dependencies, section toggles and APPLIED picker changes — and
# ignores search, pending picker edits and a cancelled picker.
RSpec.describe "Role Edit — live inventory summary (browser)", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Depot", kind: "central") }
  let!(:annex)   { business.warehouses.create!(name: "Annex Depot", kind: "central") }
  let!(:role) do
    inventory_role!(business, name: "Clerks",
                              permissions: %w[view_goods_receipts view_suppliers create_goods_receipts view_stock_issues approve_stock_issues],
                              warehouses: [ main ])
  end

  def stat(testid) = find("[data-testid='inventory-live-summary'] [data-testid='#{testid}']", visible: :all)
  def counts
    %w[summary-enabled summary-scoped summary-business-wide summary-branch summary-selected summary-all summary-warnings]
      .to_h { [ _1.delete_prefix("summary-").to_sym, stat(_1)["data-count"].to_i ] }
  end

  def expect_counts(**expected)
    expected.each { |key, value| expect(page).to have_css("[data-testid='summary-#{key.to_s.tr('_', '-')}'][data-count='#{value}']", visible: :all) }
  end

  def needs_scope = all("[data-testid='summary-needs-scope'] a").map { _1["data-perm"] }

  before do
    select_warehouses!(role, [], permissions: %w[approve_stock_issues]) # one warning to start with
    sign_in owner
    visit edit_admin_permission_role_path(role)
    show_all_permission_panels # 2026-12-06: every area at once (one is shown at a time)
  end

  it "starts from the form, then follows ticks and unticks" do
    expect_counts(enabled: 5, scoped: 4, business_wide: 1, branch: 0, selected: 3, all: 0, warnings: 1)
    expect(stat("summary-enabled")).to have_text(I18n.t("admin.permission_roles.inventory_sections.summary.enabled", count: 5, total: 40))
    expect(needs_scope).to eq(%w[approve_stock_issues])

    check "perm_confirm_goods_receipts", allow_label_click: true # scoped, no scope yet
    expect_counts(enabled: 6, scoped: 5, warnings: 2)
    expect(needs_scope).to contain_exactly("approve_stock_issues", "confirm_goods_receipts")

    check "perm_manage_suppliers", allow_label_click: true       # business-wide
    expect_counts(enabled: 7, scoped: 5, business_wide: 2, warnings: 2)

    uncheck "perm_confirm_goods_receipts", allow_label_click: true
    expect_counts(enabled: 6, scoped: 4, warnings: 1)
  end

  it "follows dependency auto-ticking and auto-unticking" do
    check "perm_create_stock_transfers", allow_label_click: true # also ticks view_stock_transfers
    expect(find("#perm_view_stock_transfers", visible: :all)).to be_checked
    expect_counts(enabled: 7, scoped: 6, warnings: 3)

    uncheck "perm_view_stock_issues", allow_label_click: true    # also unticks approve_stock_issues
    expect(find("#perm_approve_stock_issues", visible: :all)).not_to be_checked
    expect_counts(enabled: 5, scoped: 4, selected: 2, warnings: 2)
    expect(needs_scope).to contain_exactly("create_stock_transfers", "view_stock_transfers")
  end

  # A real click on the section's "All" checkbox (fixed 2026-11-29: its label
  # no longer cancels the click).
  def click_section_all(group) = find("##{group} .permission-group__toggle").click

  it "follows a section's All toggle" do
    click_section_all("inventory_purchasing")
    expect_counts(enabled: 10, scoped: 9, warnings: 6) # Purchasing: its View and four operations
    click_section_all("inventory_purchasing")
    expect_counts(enabled: 5, scoped: 4, warnings: 1)
  end

  it "counts picker changes only once applied, and not at all when cancelled" do
    picker = open_scope_picker(:approve_stock_issues)
    picker_option(main).find("input").check
    expect_counts(warnings: 1, selected: 3) # pending only
    picker.find("[data-testid='scope-picker-cancel']").click
    expect_counts(warnings: 1, selected: 3)

    choose_warehouse_scope(:approve_stock_issues, "branch_warehouse")
    expect_counts(warnings: 0, branch: 1, selected: 3)
    expect(page).to have_css("[data-testid='summary-no-warnings']", visible: :visible)
    expect(page).to have_no_css("[data-testid='summary-warnings']", visible: :visible)

    picker = open_scope_picker(:create_goods_receipts)
    picker.find("[data-testid='scope-picker-select-listed']").click
    picker.find("[data-testid='scope-picker-apply']").click
    expect_counts(selected: 3, all: 1) # create_goods_receipts lists both itself; others are not merged in

    choose_warehouse_scope(:view_goods_receipts, "selected_warehouses")
    picker = open_scope_picker(:view_goods_receipts)
    picker.find("[data-testid='scope-picker-clear']").click
    picker.find("[data-testid='scope-picker-apply']").click
    expect_counts(selected: 2, warnings: 1)
    expect(needs_scope).to eq(%w[view_goods_receipts])
  end

  it "is not changed by search" do
    before = counts
    find("[data-permission-role-form-target='searchInput']").fill_in(with: "void_")
    expect(page).to have_css("[data-testid='permission-card-void_goods_receipts']", visible: :visible)
    expect(counts).to eq(before)
    find("[data-permission-role-form-target='searchInput']").fill_in(with: "")
    expect(counts).to eq(before)
    expect(page).to have_no_css("[data-testid='unsaved-changes']", visible: :visible)
  end

  it "links a warning and a section into the existing navigation" do
    find("[data-testid='summary-needs-scope'] a[data-perm='approve_stock_issues']").click
    expect(page).to have_css("#inventory_stock_issues", visible: :visible)
    expect(page).to have_no_css("#inventory_goods_receiving", visible: :visible) # one area at a time (2026-12-06)
    expect(find("[data-testid='section-nav-stock_issues']")["aria-current"]).to eq("true")

    find("[data-testid='summary-section-goods_receiving']").click
    expect(page).to have_css("#inventory_goods_receiving", visible: :visible)
    expect(page).to have_no_css("#inventory_stock_issues", visible: :visible)
  end

  it "works in Arabic (RTL) on a phone-sized screen" do
    owner.update!(preferred_locale: "ar")
    page.current_window.resize_to(390, 844)
    visit edit_admin_permission_role_path(role)
    expect(page).to have_css("html[dir='rtl']")
    expect(stat("summary-enabled")).to have_text(I18n.t("admin.permission_roles.inventory_sections.summary.enabled", count: 5, total: 40, locale: :ar))
    check "perm_manage_suppliers", allow_label_click: true
    expect(stat("summary-enabled")).to have_text(I18n.t("admin.permission_roles.inventory_sections.summary.enabled", count: 6, total: 40, locale: :ar))
    expect(find("[data-testid='transfer-endpoint-dispatch_stock_transfers']", visible: :all).text(:all).squish)
      .to eq(I18n.t("admin.permission_roles.inventory_sections.endpoints.source", locale: :ar))
    overflow = page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth + 1")
    expect(overflow).to be(false)
  ensure
    page.current_window.resize_to(1400, 1000)
  end
end
