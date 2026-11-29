require "rails_helper"

# Bug fix (2026-11-29): a permission group's "All" checkbox did nothing when
# clicked — its label's inline onclick called event.preventDefault(), which
# cancelled the checkbox click (since 079b9a95, every group). The label now only
# stops the click from bubbling to the group's <summary>, so the group is not
# opened or closed by it. Selection logic (permission-role-form#toggleGroup,
# with its dependency handling) is unchanged; no confirmation is added here.
RSpec.describe "Role Edit — permission group All toggle", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Depot", kind: "central") }
  let!(:role)    { inventory_role!(business, name: "Clerks", permissions: %w[view_goods_receipts view_employees], warehouses: [ main ]) }

  def group(key) = find("details[data-group='#{key}']")
  def all_toggle(key) = group(key).find(".permission-group__toggle")
  def boxes(key) = group(key).all("input[type='checkbox'][data-perm]", visible: :all)
  def checked(key) = boxes(key).select(&:checked?).map { _1["data-perm"] }
  def open?(key) = page.evaluate_script("document.querySelector(\"details[data-group='#{key}']\").open")

  def visit_role(locale: "en")
    owner.update!(preferred_locale: locale)
    sign_in owner
    visit edit_admin_permission_role_path(role)
  end

  it "selects every permission of a non-inventory group, then deselects them, without opening or closing the group" do
    visit_role
    perms = PermissionRole::PERMISSION_GROUPS[:payroll]
    was_open = open?("payroll")

    all_toggle("payroll").click
    # P6.5: 10+ permissions at once are confirmed first, listing them; Cancel changes nothing.
    expect(role_confirm_dialog.find("[data-testid='role-confirm-list']")).to have_text(I18n.t("admin.permission_roles.permissions.view_payroll"))
    cancel_role_confirm
    expect(checked("payroll")).to be_empty
    expect(page).to have_no_css("[data-testid='unsaved-changes']", visible: :visible)
    all_toggle("payroll").click
    accept_role_confirm
    expect(checked("payroll")).to match_array(perms)
    expect(group("payroll").find("[data-testid='group-count-payroll']"))
      .to have_text(I18n.t("admin.permission_roles.form.group_count", selected: perms.size, total: perms.size))
    expect(open?("payroll")).to eq(was_open)
    expect(page).to have_css("[data-testid='unsaved-changes']", visible: :visible)

    all_toggle("payroll").click
    expect(checked("payroll")).to be_empty
    expect(open?("payroll")).to eq(was_open)
  end

  it "also works when the label text is clicked, and leaves other groups alone" do
    visit_role
    employees_before = checked("employees")
    group("attendance").find(".permission-group__select-all span").click
    expect(checked("attendance")).to match_array(PermissionRole::PERMISSION_GROUPS[:attendance])
    expect(checked("employees")).to eq(employees_before)
  end

  it "toggles an inventory section, updating its counts and the live summary" do
    visit_role
    all_toggle("inventory_purchasing").click
    expect(checked("inventory_purchasing")).to match_array(PermissionRolesHelper::INVENTORY_DISPLAY_SECTIONS[:purchasing])
    expect(find("[data-testid='section-nav-count-purchasing']")).to have_text("5/5")
    expect(page).to have_css("[data-testid='summary-enabled'][data-count='6']", visible: :all)
    expect(page).to have_css("[data-testid='summary-warnings'][data-count='5']", visible: :all) # each still needs its own scope
    expect(page).to have_css("[data-testid='section-nav-warning-purchasing']", visible: :visible)

    all_toggle("inventory_purchasing").click
    expect(checked("inventory_purchasing")).to be_empty
    expect(page).to have_css("[data-testid='summary-enabled'][data-count='1']", visible: :all)
    expect(page).to have_css("[data-testid='summary-warnings'][data-count='0']", visible: :all)
  end

  it "keeps dependency behaviour: ticking a section adds what it requires, clearing a requirement removes its dependents" do
    role.update!(permissions: %w[view_employees]) # nothing inventory
    visit_role
    page.execute_script("document.querySelectorAll('details.permission-group').forEach((d) => { d.open = true })")
    # 2026-11-29: every section holds its own View, so the requirement is ticked with it.
    find("#perm_create_purchase_requests", visible: :all).check # requires View Purchase Requests
    expect(find("#perm_view_purchase_requests", visible: :all)).to be_checked

    all_toggle("inventory_stock_transfers").click
    accept_role_confirm # ten permissions at once
    expect(checked("inventory_stock_transfers")).to match_array(PermissionRolesHelper::INVENTORY_DISPLAY_SECTIONS[:stock_transfers])

    find("#perm_view_purchase_requests", visible: :all).uncheck # its dependents go with it, as before
    expect(checked("inventory_purchasing")).to be_empty
    find("#perm_view_stock_transfers", visible: :all).uncheck
    expect(checked("inventory_stock_transfers")).to be_empty
  end

  it "keeps the scope chips truthful after a toggle (no scope is invented)" do
    visit_role
    all_toggle("inventory_goods_receiving").click
    %w[create_goods_receipts approve_goods_receipts confirm_goods_receipts void_goods_receipts].each do |perm|
      chip = find("[data-testid='scope-chip-#{perm}']", visible: :all) # the toggle does not open the section
      expect(chip["data-state"]).to eq("missing")
      expect(chip.text(:all)).to include(I18n.t("admin.permission_roles.warehouse_scope.chip.missing"))
      expect(find("[data-testid='warehouse-scope-#{perm}'] select", visible: :all).value).to eq("")
    end
  end

  it "works in Arabic (RTL)" do
    visit_role(locale: "ar")
    expect(page).to have_css("html[dir='rtl']")
    all_toggle("payroll").click
    expect(role_confirm_dialog).to have_text(I18n.t("admin.permission_roles.form_safety.enable_title", locale: :ar))
    accept_role_confirm
    expect(checked("payroll")).to match_array(PermissionRole::PERMISSION_GROUPS[:payroll])
    all_toggle("payroll").click
    expect(checked("payroll")).to be_empty
  end
end
