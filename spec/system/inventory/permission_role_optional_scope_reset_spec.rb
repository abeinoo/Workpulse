require "rails_helper"

# Regression (2026-12-01): through Role Edit, an admin can reset Manage
# Products' OPTIONAL warehouse scope to None after one was configured — the
# picker offers "None" on that row only; Apply empties the scope and the
# warehouse list; Save persists it; re-opening the role shows None. Before the
# fix the picker offered only Branch / Selected warehouses, "Clear selection"
# was refused on save, and unticking / re-ticking kept the old scope.
RSpec.describe "Role Edit — reset Manage Products' warehouse scope to None (browser)", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Depot", kind: "central") }
  let!(:role) do
    inventory_role!(business, name: "Catalogue", permissions: %w[view_products manage_products],
                              permission_scopes: { "manage_products" => "selected_warehouses" }, warehouses: [ main ])
      .tap { select_warehouses!(_1, [ main ], permissions: %w[manage_products]) }
  end

  def rows = PermissionRoleWarehouseScope.where(permission_role_id: role.id, permission: "manage_products").pluck(:warehouse_id)
  def chip_text(key) = I18n.t("admin.permission_roles.warehouse_scope.chip.#{key}")

  def visit_role
    sign_in owner
    visit edit_admin_permission_role_path(role)
    page.execute_script("document.querySelectorAll('details.permission-group').forEach((d) => { d.open = true })")
  end

  def save_role
    click_button I18n.t("forms.save")
    expect(page).to have_current_path(admin_permission_role_path(role))
  end

  it "offers None only on the optional row" do
    visit_role
    picker = open_scope_picker(:view_products)
    expect(picker).to have_no_css("[data-testid='scope-picker-kind-none']") # hidden on a mandatory scope
    picker.find("[data-testid='scope-picker-cancel']").click

    picker = open_scope_picker(:manage_products)
    none = picker.find("[data-testid='scope-picker-kind-none']")
    expect(none).not_to be_disabled
    expect(picker).to have_text(I18n.t("admin.permission_roles.warehouse_scope.options.none"))
  end

  it "resets Selected warehouses to None, persists it, and shows None after re-opening the role" do
    visit_role
    expect(scope_chip(:manage_products)).to have_text(chip_text_all(1))

    picker = open_scope_picker(:manage_products)
    picker.find("[data-testid='scope-picker-kind-none']").click
    expect(picker.find("[data-inventory-scope-picker-target='listPanel']", visible: :all)).not_to be_visible
    picker.find("[data-testid='scope-picker-apply']").click
    expect(page).to have_no_css("[data-testid='scope-picker'][open]")

    expect(scope_chip(:manage_products)).to have_text(chip_text("unscoped"))
    expect(scope_value(:manage_products)).to eq("")
    expect(carried_scope_ids(:manage_products)).to be_empty
    expect(find("[data-testid='warehouse-scope-manage_products']")[:class]).not_to include("permission-scope-row--required")

    save_role
    role.reload
    expect(role.permissions).to include("manage_products")
    expect(role.warehouse_scope_for("manage_products")).to be_nil
    expect(rows).to be_empty

    # Re-opened: None, and None is the picker's current choice.
    visit_role
    expect(scope_chip(:manage_products)).to have_text(chip_text("unscoped"))
    expect(scope_value(:manage_products)).to eq("")
    picker = open_scope_picker(:manage_products)
    expect(picker.find("[data-testid='scope-picker-kind-none']")).to be_checked
    picker.find("[data-testid='scope-picker-cancel']").click

    # Saving the re-opened role unchanged keeps None.
    save_role
    expect(role.reload.warehouse_scope_for("manage_products")).to be_nil
    expect(rows).to be_empty
  end

  it "can configure a scope again after None" do
    role.update!(permission_scopes: role.permission_scopes.except("manage_products"))
    PermissionRoleWarehouseScope.where(permission_role_id: role.id, permission: "manage_products").delete_all

    visit_role
    choose_warehouse_scope(:manage_products, "selected_warehouses", warehouses: [ main ])
    save_role
    expect(role.reload.warehouse_scope_for("manage_products")).to eq("selected_warehouses")
    expect(rows).to eq([ main.id ])
  end

  def chip_text_all(count) = I18n.t("admin.permission_roles.warehouse_scope.chip.all", count: count)
end
