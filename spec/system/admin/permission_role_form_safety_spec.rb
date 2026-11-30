require "rails_helper"

# P6.5 (2026-11-29): Role Edit safety in a browser — confirmation before a
# broad permission or 10+ permissions at once, Review changes, Discard
# changes, and a refused save that points at the affected rows. All
# display-only: the server stays authoritative.
RSpec.describe "Role Edit — confirmations, review, discard and errors (browser)", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:alpha)   { business.warehouses.create!(name: "Alpha Depot", kind: "central") }
  let!(:beta)    { business.warehouses.create!(name: "Beta Depot", kind: "central") }
  let!(:role) do
    inventory_role!(business, name: "Clerks", permissions: %w[view_goods_receipts create_goods_receipts view_employees], warehouses: [ alpha ])
  end

  def unsaved? = page.has_css?("[data-testid='unsaved-changes']", visible: :visible, wait: 0.3)
  def box(perm) = find("#perm_#{perm}", visible: :all)

  def visit_role(locale: "en")
    owner.update!(preferred_locale: locale)
    sign_in owner
    visit edit_admin_permission_role_path(role)
    page.execute_script("document.querySelectorAll('details.permission-group').forEach((d) => { d.open = true })")
  end

  describe "confirmations" do
    before { visit_role }

    it "explains Manage Inventory before enabling it; Cancel leaves it off and the form unchanged" do
      find("[data-testid='permission-card-manage_inventory'] .permission-card__toggle").click
      dialog = role_confirm_dialog
      expect(dialog).to have_text(I18n.t("admin.permission_roles.form_safety.broad_title"))
      expect(dialog.find("[data-testid='role-confirm-broad']"))
        .to have_text(I18n.t("admin.permission_roles.permission_descriptions.manage_inventory")[0, 60])
      cancel_role_confirm
      expect(box(:manage_inventory)).not_to be_checked
      expect(unsaved?).to be(false)
      expect(page).to have_css("[data-testid='summary-enabled'][data-count='2']", visible: :all)

      find("[data-testid='permission-card-manage_inventory'] .permission-card__toggle").click
      accept_role_confirm
      expect(box(:manage_inventory)).to be_checked
      expect(unsaved?).to be(true)
      expect(page).to have_css("[data-testid='summary-enabled'][data-count='3']", visible: :all)
      expect(scope_chip(:manage_inventory)).to have_text(I18n.t("admin.permission_roles.warehouse_scope.chip.missing"))
    end

    it "uses one dialog for a section All that would enable Manage Inventory, listing it first" do
      find("details#inventory_access_catalogue .permission-group__toggle").click
      list = role_confirm_dialog.find("[data-testid='role-confirm-list']")
      expect(list.all("li").first["data-perm"]).to eq("manage_inventory")
      expect(role_confirm_dialog).to have_css("[data-testid='role-confirm-broad']", visible: :visible)
      accept_role_confirm
      expect(page).to have_no_css("[data-testid='role-confirm-dialog'][open]") # no second dialog
      PermissionRolesHelper::INVENTORY_DISPLAY_SECTIONS[:access_catalogue].each { expect(box(_1)).to be_checked }
    end

    it "does not ask for small changes, nor when deselecting" do
      find("details#inventory_purchasing .permission-group__toggle").click # 4 permissions
      expect(page).to have_no_css("[data-testid='role-confirm-dialog'][open]")
      expect(box(:create_purchase_requests)).to be_checked
      find("details#inventory_purchasing .permission-group__toggle").click
      expect(page).to have_no_css("[data-testid='role-confirm-dialog'][open]")
      expect(box(:create_purchase_requests)).not_to be_checked
    end

    it "confirms Select all permissions" do
      click_button I18n.t("admin.permission_roles.form.select_all")
      expect(role_confirm_dialog.find("[data-testid='role-confirm-count']")).to have_text(
        I18n.t("admin.permission_roles.form_safety.enable_count", count: PermissionRole::PERMISSION_GROUPS.values.flatten.uniq.size - 3))
      cancel_role_confirm
      expect(box(:manage_inventory)).not_to be_checked
    end
  end

  describe "Review changes" do
    before { visit_role }

    it "lists enabled and disabled permissions, scope changes and warnings against the saved role, without changing the form" do
      check "perm_confirm_goods_receipts", allow_label_click: true
      uncheck "perm_view_employees", allow_label_click: true
      choose_warehouse_scope(:create_goods_receipts, "selected_warehouses", warehouses: [ beta ])
      fill_in "permission_role[name]", with: "Store clerks"

      find("[data-testid='review-changes']").click
      review = find("[data-testid='role-review-dialog'][open]")
      expect(review.find("[data-testid='review-details']")).to have_text("Clerks → Store clerks")
      expect(review.find("[data-testid='review-enabled']")).to have_text(I18n.t("admin.permission_roles.permissions.confirm_goods_receipts"))
      expect(review.find("[data-testid='review-disabled']")).to have_text(I18n.t("admin.permission_roles.permissions.view_employees"))
      expect(review.find("[data-testid='review-scopes']")).to have_text("Alpha Depot → ")
      expect(review.find("[data-testid='review-scopes']")).to have_text("Alpha Depot, Beta Depot")
      expect(review.find("[data-testid='review-warnings']")).to have_text(I18n.t("admin.permission_roles.permissions.confirm_goods_receipts"))

      review.find("[data-testid='role-review-close']").click
      expect(page).to have_no_css("[data-testid='role-review-dialog'][open]")
      expect(page.evaluate_script("document.activeElement.dataset.testid")).to eq("review-changes")
      expect(box(:confirm_goods_receipts)).to be_checked
    end

    it "says there is nothing to review on an unchanged role" do
      find("[data-testid='review-changes']").click
      expect(find("[data-testid='role-review-dialog'][open]")).to have_text(I18n.t("admin.permission_roles.form_safety.review_none"))
    end
  end

  describe "Discard changes" do
    before { visit_role }

    it "is available only with unsaved changes, asks first, then restores the saved role" do
      expect(find("[data-testid='discard-changes']")).to be_disabled
      check "perm_confirm_goods_receipts", allow_label_click: true
      choose_warehouse_scope(:create_goods_receipts, "branch_warehouse")
      expect(find("[data-testid='discard-changes']")).not_to be_disabled

      find("[data-testid='discard-changes']").click
      expect(role_confirm_dialog).to have_text(I18n.t("admin.permission_roles.form_safety.discard_title"))
      cancel_role_confirm
      expect(box(:confirm_goods_receipts)).to be_checked

      find("[data-testid='discard-changes']").click
      accept_role_confirm
      expect(page).to have_css("[data-testid='inventory-module']")
      expect(box(:confirm_goods_receipts)).not_to be_checked
      expect(scope_value(:create_goods_receipts)).to eq("selected_warehouses")
      expect(carried_scope_ids(:create_goods_receipts)).to eq([ alpha.id ])
      expect(unsaved?).to be(false)
      expect(role.reload.permissions).to contain_exactly("view_goods_receipts", "create_goods_receipts", "view_employees") # nothing saved
    end
  end

  describe "a refused save" do
    it "keeps the input, flags it unsaved, and links each error to its row and section" do
      visit_role
      check "perm_confirm_goods_receipts", allow_label_click: true # no scope chosen: the server refuses
      click_button I18n.t("forms.save")

      errors = find("[data-testid='permission-form-errors']")
      expect(page.evaluate_script("document.activeElement.dataset.testid")).to eq("permission-form-errors")
      expect(errors).to have_link(I18n.t("admin.permission_roles.permissions.confirm_goods_receipts"))
      expect(find("[data-testid='permission-error-confirm_goods_receipts']"))
        .to have_text(I18n.t("admin.permission_roles.permissions.confirm_goods_receipts"))
      expect(page).to have_css("[data-testid='section-nav-error-goods_receiving']", visible: :all)
      expect(box(:confirm_goods_receipts)).to be_checked # the user's input is kept
      expect(unsaved?).to be(true)

      errors.find("[data-testid='permission-form-error-link-confirm_goods_receipts']").click
      expect(page.evaluate_script("document.activeElement.id")).to eq("perm_confirm_goods_receipts")

      find("[data-testid='review-changes']").click # still compared with the role as saved
      expect(find("[data-testid='role-review-dialog'][open] [data-testid='review-enabled']"))
        .to have_text(I18n.t("admin.permission_roles.permissions.confirm_goods_receipts"))
      expect(role.reload.permissions).not_to include("confirm_goods_receipts")
    end
  end

  it "works in Arabic (RTL) on a phone-sized screen" do
    page.current_window.resize_to(390, 844)
    visit_role(locale: "ar")
    find("[data-testid='permission-card-manage_inventory'] .permission-card__toggle").click
    expect(role_confirm_dialog).to have_text(I18n.t("admin.permission_roles.form_safety.broad_title", locale: :ar))
    width = page.evaluate_script("document.querySelector('[data-testid=role-confirm-dialog]').getBoundingClientRect().width")
    expect(width).to be >= 380
    accept_role_confirm
    find("[data-testid='review-changes']").click
    expect(find("[data-testid='role-review-dialog'][open]")).to have_text(I18n.t("admin.permission_roles.form_safety.review_broad_on", locale: :ar))
    find("[data-testid='role-review-close']").click
    expect(page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth + 1")).to be(false)
  ensure
    page.current_window.resize_to(1400, 1000)
  end
end
