require "rails_helper"

# Browser checks for the inventory permission work (2026-11-28):
#   * Transfers in Transit is reachable from the Stock Transfers list for a
#     dispatcher without view_inventory_reports (no Overview), and opens;
#   * Role Edit: Branch warehouse is disabled for a non-owner editor (I1);
#     "Apply defaults" with a preset that holds inventory permissions shows
#     their scope rows and the "choose a scope" notice, which clears once a
#     scope is chosen (I6); a retired permission never appears.
RSpec.describe "Inventory permission UI (browser)", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:branch)  { create(:branch, business: business, name: "North", branch_type: "sales") }
  let!(:source)  { business.warehouses.create!(name: "Main Depot", kind: "central") }
  let!(:dest)    { business.warehouses.create!(name: "North Store", kind: "branch", branch: branch) }

  it "links a dispatcher without the Overview to Transfers in Transit from the Stock Transfers list" do
    dispatcher = user_with_stock_permissions(business, :view_stock_transfers, :dispatch_stock_transfers, warehouses: [ source ])
    sign_in dispatcher
    visit inventory_stock_transfers_path

    expect(page).to have_no_link(href: inventory_root_path)
    find("[data-testid='transfers-in-transit-link']").click
    expect(page).to have_current_path(inventory_transfers_in_transit_index_path)
    expect(page).to have_content(I18n.t("inventory.transfers_in_transit.title"))
  end

  describe "Role Edit" do
    let!(:role) do
      inventory_role!(business, name: "Clerks", permissions: %w[view_goods_receipts], warehouses: [ source ])
    end

    def open_all = show_all_permission_panels # 2026-12-06: every area at once (one is shown at a time)

    it "disables Branch warehouse for a non-owner editor and explains why" do
      admin_role = inventory_role!(business, name: "Admins", permissions: %w[manage_roles view_goods_receipts], warehouses: [ source ])
      admin = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, admin_role.id) }
      sign_in admin
      visit edit_admin_permission_role_path(role)
      open_all

      row = find("[data-testid='warehouse-scope-view_goods_receipts']")
      expect(row.find("option[value='branch_warehouse']", visible: :all)).to be_disabled
      picker = open_scope_picker(:view_goods_receipts) # P6.2: the shared picker
      expect(picker.find("[data-testid='scope-picker-kind-branch_warehouse']")).to be_disabled
      expect(picker).to have_content(I18n.t("admin.permission_roles.warehouse_scope.branch_owner_only"))
    end

    it "shows the scope rows and a notice after Apply defaults with an inventory preset, cleared once scopes are chosen" do
      sign_in owner
      visit new_admin_permission_role_path
      open_all
      expect(page).to have_no_css("[data-testid='scope-notice']", visible: :visible)

      select I18n.t("admin.permission_roles.role_types.accountant"), from: "permission_role[role_type]"
      find("[data-permission-role-form-target='applyDefaultsBtn']", match: :first).click
      expect(role_confirm_dialog).to have_text(I18n.t("admin.permission_roles.form.apply_defaults_confirm")) # P6.5: the same dialog
      accept_role_confirm

      expect(page).to have_css("[data-testid='scope-notice']", visible: :visible)
      expect(page).to have_css("[data-testid='warehouse-scope-view_goods_receipts'].permission-scope-row--required", visible: :visible)

      # Every warehouse-scoped permission the preset holds (its View Inventory became its equivalent Views).
      (PermissionRole::DEFAULT_PERMISSIONS_BY_ROLE_TYPE["accountant"] & PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS).each do |perm|
        choose_warehouse_scope(perm, "branch_warehouse")
      end
      expect(page).to have_no_css("[data-testid='scope-notice']", visible: :visible)
    end

    it "never shows a retired permission, even on a role that still holds one" do
      role.update_column(:permissions, role.permissions + %w[manage_stock_receipts])
      sign_in owner
      visit edit_admin_permission_role_path(role)
      expect(page).to have_no_css("[data-testid='legacy-permissions']")
      expect(page).to have_no_content(I18n.t("admin.permission_roles.permissions.manage_stock_receipts"))
      expect(page).to have_no_field("perm_manage_stock_receipts")
    end

    it "updates group counts live, opens collapsed groups on search (by key), and flags unsaved changes" do
      sign_in owner
      visit edit_admin_permission_role_path(role)
      # P6.1: approve_goods_receipts is displayed in the Goods Receiving section.
      count = find("[data-testid='group-count-inventory_goods_receiving']", visible: :all)
      expect(count).to have_text(I18n.t("admin.permission_roles.form.group_count", selected: 1, total: 5))
      expect(page).to have_no_css("[data-testid='unsaved-changes']", visible: :visible)

      fill_in placeholder: I18n.t("admin.permission_roles.form.search_placeholder"), with: "approve_goods"
      expect(page).to have_css("[data-testid='permission-card-approve_goods_receipts']", visible: :visible)
      expect(page).to have_no_css("[data-testid='unsaved-changes']", visible: :visible) # searching is not an edit

      check "perm_approve_goods_receipts", allow_label_click: true
      expect(count).to have_text(I18n.t("admin.permission_roles.form.group_count", selected: 2, total: 5))
      expect(page).to have_css("[data-testid='unsaved-changes']", visible: :visible)
    end

    it "stays usable on a phone-sized screen in Arabic (RTL)" do
      owner.update!(preferred_locale: "ar")
      page.current_window.resize_to(390, 844)
      sign_in owner
      visit edit_admin_permission_role_path(role)
      expect(page).to have_css("html[dir='rtl']")
      open_inventory_tools # 2026-12-06: folded under the inventory tools line, then "About inventory permissions"
      find("[data-testid='inventory-module-about']").click
      expect(page).to have_css("[data-testid='inventory-module-intro']", visible: :visible)
      overflow = page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth + 1")
      expect(overflow).to be(false)
    ensure
      page.current_window.resize_to(1400, 1000)
    end
  end
end
