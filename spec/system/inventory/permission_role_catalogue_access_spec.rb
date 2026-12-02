require "rails_helper"

# Catalogue access (2026-11-29) on Role Edit: Access & Catalogue shows View
# (read-only) and Manage per resource; ticking Manage ticks its View (the
# dependency), unticking View unticks its Manage; View / Manage Warehouses and
# View Products need a warehouse scope, Manage Products' scope is optional
# (only for Exclude from warehouse, 2026-12-01) and suppliers are
# business-wide; saving stores the keys as chosen.
RSpec.describe "Role Edit — catalogue View / Manage (browser)", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Depot", kind: "central") }
  let!(:role)    { inventory_role!(business, name: "Clerks", permissions: %w[view_suppliers], warehouses: [ main ]) }

  def box(perm) = find("#perm_#{perm}", visible: :all)
  def tick(perm) = find("[data-testid='permission-card-#{perm}'] .permission-card__toggle").click

  def visit_role(locale: "en")
    owner.update!(preferred_locale: locale)
    sign_in owner
    visit edit_admin_permission_role_path(role)
    page.execute_script("document.querySelectorAll('details.permission-group').forEach((d) => { d.open = true })")
  end

  it "groups View and Manage per resource, with the dependency applied both ways, and saves the keys" do
    visit_role
    %w[warehouses products suppliers].each do |resource|
      group = find("[data-testid='catalogue-group-#{resource}']")
      expect(group).to have_text(I18n.t("admin.permission_roles.inventory_sections.catalogue.#{resource}.title"))
      expect(group).to have_css("[data-testid='capability-view_#{resource}']", text: I18n.t("admin.permission_roles.capabilities.view"))
      expect(group).to have_css("[data-testid='capability-manage_#{resource}']", text: I18n.t("admin.permission_roles.capabilities.manage"))
    end

    tick(:manage_products)
    expect(box(:view_products)).to be_checked
    # 2026-12-01: Manage Products' warehouse scope is optional (only for
    # Exclude from warehouse): unset is valid — no warning, the role saves.
    expect(scope_chip(:manage_products)).to have_text(I18n.t("admin.permission_roles.warehouse_scope.chip.unscoped"))
    expect(find("[data-testid='warehouse-scope-manage_products']")[:class]).not_to include("permission-scope-row--required")
    # View Products shows available stock in its own warehouse scope: it needs one.
    expect(scope_chip(:view_products)).to have_text(I18n.t("admin.permission_roles.warehouse_scope.chip.missing"))
    choose_warehouse_scope(:view_products, "selected_warehouses", warehouses: [ main ])

    tick(:manage_warehouses)
    expect(box(:view_warehouses)).to be_checked
    expect(scope_chip(:manage_warehouses)).to have_text(I18n.t("admin.permission_roles.warehouse_scope.chip.missing"))
    choose_warehouse_scope(:view_warehouses, "selected_warehouses", warehouses: [ main ])
    choose_warehouse_scope(:manage_warehouses, "selected_warehouses", warehouses: [ main ])

    tick(:manage_suppliers)
    expect(box(:view_suppliers)).to be_checked
    tick(:view_suppliers) # unticking View removes its Manage
    expect(box(:manage_suppliers)).not_to be_checked

    find("[data-testid='review-changes']").click
    review = find("[data-testid='role-review-dialog'][open] [data-testid='review-enabled']")
    expect(review).to have_text(I18n.t("admin.permission_roles.permissions.manage_warehouses"))
    find("[data-testid='role-review-close']").click

    click_button I18n.t("forms.save")
    expect(page).to have_current_path(admin_permission_role_path(role))
    expect(role.reload.permissions).to include("view_products", "manage_products", "view_warehouses", "manage_warehouses")
    expect(role.permissions).not_to include("manage_suppliers", "view_suppliers")
    expect(OrganizationAccess::RoleWarehouseScopes.selections_for(role: role)["manage_warehouses"]).to eq([ main.id ])
    expect(role.warehouse_scope_for("manage_products")).to be_nil # saved without its optional scope
  end

  it "renders the groups in Arabic (RTL)" do
    visit_role(locale: "ar")
    expect(page).to have_css("html[dir='rtl']")
    expect(find("[data-testid='catalogue-group-suppliers']"))
      .to have_text(I18n.t("admin.permission_roles.inventory_sections.catalogue.suppliers.title", locale: :ar))
    expect(find("[data-testid='capability-manage_suppliers']")).to have_text(I18n.t("admin.permission_roles.capabilities.manage", locale: :ar))
    expect(page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth + 1")).to be(false)
  end
end
