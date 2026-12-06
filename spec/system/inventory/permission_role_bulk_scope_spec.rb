require "rails_helper"

# P6.4 (2026-11-29): bulk warehouse scope on Role Edit, in a browser. The
# "Include" controls never grant anything; the preview never touches the form;
# a change any included permission cannot take is blocked as a whole; Apply
# writes only the rows' existing fields; the role is not saved from here.
RSpec.describe "Role Edit — bulk warehouse scope (browser)", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:alpha)   { business.warehouses.create!(name: "Alpha Depot", kind: "central") }
  let!(:beta)    { business.warehouses.create!(name: "Beta Depot", kind: "central") }
  let!(:closed)  { business.warehouses.create!(name: "Closed Depot", kind: "central").tap { _1.update!(status: "inactive") } }
  let!(:role) do
    inventory_role!(business, name: "Clerks",
                              permissions: %w[view_goods_receipts view_suppliers create_goods_receipts approve_goods_receipts],
                              permission_scopes: { "approve_goods_receipts" => "branch_warehouse" }, warehouses: [ alpha ])
  end

  def bulk_target(perm) = find("[data-testid='bulk-target-#{perm}'] input", visible: :all)
  def include!(*perms) = perms.each { find("[data-testid='bulk-target-#{_1}']").click }
  def bulk_dialog = find("[data-testid='bulk-dialog'][open]")
  def unsaved? = page.has_css?("[data-testid='unsaved-changes']", visible: :visible, wait: 0.3)

  def visit_role(user = owner)
    sign_in user
    visit edit_admin_permission_role_path(role)
    show_all_permission_panels # 2026-12-06: every area at once (one is shown at a time)
  end

  def preview(kind, warehouses: [])
    find("[data-testid='bulk-choose']").click
    dialog = bulk_dialog
    dialog.find("[data-testid='bulk-kind-#{kind}']").click
    warehouses.each { |warehouse| dialog.find("[data-testid='bulk-option-#{warehouse.id}'] input").check }
    dialog.find("[data-testid='bulk-preview']").click
    dialog
  end

  describe "as the owner" do
    before { visit_role }

    it "offers Include only on granted warehouse-scoped rows; including grants nothing and is not a form change" do
      expect(page).to have_no_css("[data-testid='bulk-target-create_goods_receipts']", visible: :visible)
      open_inventory_tools; find("[data-testid='bulk-start']").click
      expect(page).to have_css("[data-testid='bulk-target-create_goods_receipts']", visible: :visible)
      expect(bulk_target(:confirm_goods_receipts)).to be_disabled           # not granted
      expect(page).to have_no_css("[data-testid='bulk-target-manage_suppliers']", visible: :all) # business-wide

      include!(:create_goods_receipts, :view_goods_receipts)
      expect(find("[data-testid='bulk-count']")).to have_text(I18n.t("admin.permission_roles.inventory_bulk.included", count: 2))
      expect(find("#perm_confirm_goods_receipts", visible: :all)).not_to be_checked
      expect(unsaved?).to be(false)

      find("[data-permission-role-form-target='searchInput']").fill_in(with: "approve_goods")
      find("[data-permission-role-form-target='searchInput']").fill_in(with: "")
      expect(bulk_target(:create_goods_receipts)).to be_checked             # search does not clear targets

      open_permission_area("inventory_goods_receiving") # a cleared search returns to the area shown before (2026-12-06)

      uncheck "perm_view_goods_receipts", allow_label_click: true                  # ungranting removes it (and dependents)
      expect(bulk_target(:view_goods_receipts)).not_to be_checked
      expect(bulk_target(:view_goods_receipts)).to be_disabled
    end

    it "previews All grantable as each permission's own explicit list, and applies it to the form only" do
      open_inventory_tools; find("[data-testid='bulk-start']").click
      include!(:view_goods_receipts, :create_goods_receipts)
      dialog = preview("all_grantable")
      expect(dialog).to have_css("[data-testid='bulk-explicit-note']", visible: :all)
      row = dialog.find("[data-testid='bulk-preview-row-create_goods_receipts']")
      expect(row).to have_text("Alpha Depot")
      expect(row).to have_text("Alpha Depot, Beta Depot")
      expect(row).not_to have_text("Closed Depot")                          # inactive: never newly added
      expect(row["data-changed"]).to eq("true")
      expect(carried_scope_ids(:create_goods_receipts)).to eq([ alpha.id ]) # the preview changed nothing
      expect(unsaved?).to be(false)

      dialog.find("[data-testid='bulk-apply']").click
      expect(page).to have_no_css("[data-testid='bulk-dialog'][open]")
      expect(carried_scope_ids(:create_goods_receipts)).to eq([ alpha.id, beta.id ])
      expect(carried_scope_ids(:view_goods_receipts)).to eq([ alpha.id, beta.id ])
      expect(scope_value(:create_goods_receipts)).to eq("selected_warehouses")
      expect(scope_chip(:create_goods_receipts)).to have_text(I18n.t("admin.permission_roles.warehouse_scope.chip.all", count: 2))
      expect(page).to have_css("[data-testid='summary-all'][data-count='2']", visible: :all)
      expect(unsaved?).to be(true)
      expect(page).to have_no_css("[data-testid='bulk-target-create_goods_receipts']", visible: :visible) # mode ended
    end

    it "cancels without changing the form, and Back returns to the scope choice" do
      open_inventory_tools; find("[data-testid='bulk-start']").click
      include!(:create_goods_receipts)
      dialog = preview("selected_warehouses", warehouses: [ beta ])
      dialog.find("[data-testid='bulk-back']").click
      expect(dialog).to have_css("[data-testid='bulk-configure']", visible: :visible)
      dialog.find("[data-testid='bulk-preview']").click
      dialog.find("[data-testid='bulk-cancel-preview']").click
      expect(page).to have_no_css("[data-testid='bulk-dialog'][open]")
      expect(carried_scope_ids(:create_goods_receipts)).to eq([ alpha.id ])
      expect(unsaved?).to be(false)
      expect(bulk_target(:create_goods_receipts)).to be_checked # still in bulk mode, to revise
    end

    it "asks for a scope and for a warehouse before previewing" do
      open_inventory_tools; find("[data-testid='bulk-start']").click
      include!(:create_goods_receipts)
      find("[data-testid='bulk-choose']").click
      bulk_dialog.find("[data-testid='bulk-preview']").click
      expect(bulk_dialog.find("[data-testid='bulk-configure-error']")).to have_text(I18n.t("admin.permission_roles.inventory_bulk.choose_scope"))
      bulk_dialog.find("[data-testid='bulk-kind-selected_warehouses']").click
      bulk_dialog.find("[data-testid='bulk-preview']").click
      expect(bulk_dialog.find("[data-testid='bulk-configure-error']")).to have_text(I18n.t("admin.permission_roles.inventory_bulk.choose_warehouse"))
      bulk_dialog.send_keys(:escape)
      expect(page).to have_no_css("[data-testid='bulk-dialog'][open]")
    end

    it "sets Branch warehouse for the owner and lists the change in Review" do
      open_inventory_tools; find("[data-testid='bulk-start']").click
      include!(:view_goods_receipts, :create_goods_receipts)
      preview("branch_warehouse").find("[data-testid='bulk-apply']").click
      expect(scope_value(:view_goods_receipts)).to eq("branch_warehouse")
      expect(scope_value(:create_goods_receipts)).to eq("branch_warehouse")

      find("[data-testid='review-changes']").click
      review = find("[data-testid='role-review-dialog'][open]")
      expect(review.find("[data-testid='review-bulk']")).to have_text(I18n.t("admin.permission_roles.permissions.create_goods_receipts"))
      expect(review.find("[data-testid='review-scopes']")).to have_text(I18n.t("admin.permission_roles.warehouse_scope.options.branch_warehouse"))
    end

    it "keeps an inactive warehouse a permission already has, and shows it as kept" do
      select_warehouses!(role, [ alpha, closed ], permissions: %w[create_goods_receipts])
      visit_role
      open_inventory_tools; find("[data-testid='bulk-start']").click
      include!(:create_goods_receipts)
      dialog = preview("all_grantable")
      expect(dialog.find("[data-testid='bulk-preview-row-create_goods_receipts']"))
        .to have_text(I18n.t("admin.permission_roles.inventory_bulk.kept_inactive", names: "Closed Depot"))
      dialog.find("[data-testid='bulk-apply']").click
      expect(carried_scope_ids(:create_goods_receipts)).to contain_exactly(alpha.id, beta.id, closed.id)
    end
  end

  describe "as a non-owner editor (each permission on its own grantable warehouses)" do
    let!(:editor_role) do
      inventory_role!(business, name: "Admins", permissions: %w[manage_roles view_goods_receipts create_goods_receipts], warehouses: [ alpha ])
        .tap { select_warehouses!(_1, [ alpha, beta ], permissions: %w[view_goods_receipts]) }
    end
    let!(:editor) { create(:user, business: business).tap { _1.update_column(:permission_role_id, editor_role.id) } }
    let!(:role) do
      inventory_role!(business, name: "Clerks", permissions: %w[view_goods_receipts create_goods_receipts], warehouses: [ alpha ])
    end

    before { visit_role(editor) }

    it "blocks the WHOLE change when one permission cannot take a warehouse, naming it — nothing is trimmed or applied" do
      open_inventory_tools; find("[data-testid='bulk-start']").click
      include!(:view_goods_receipts, :create_goods_receipts)
      dialog = preview("selected_warehouses", warehouses: [ beta ])
      blocked = dialog.find("[data-testid='bulk-blocked']")
      expect(blocked).to have_text(I18n.t("admin.permission_roles.inventory_bulk.blocked_not_grantable",
                                          permission: I18n.t("admin.permission_roles.permissions.create_goods_receipts"), names: "Beta Depot"))
      expect(blocked).not_to have_text(I18n.t("admin.permission_roles.permissions.view_goods_receipts"))
      expect(dialog.find("[data-testid='bulk-apply']")).to be_disabled
      dialog.find("[data-testid='bulk-cancel-preview']").click
      expect(carried_scope_ids(:view_goods_receipts)).to eq([ alpha.id ])
      expect(carried_scope_ids(:create_goods_receipts)).to eq([ alpha.id ])
    end

    it "resolves All grantable per permission and shows where the lists differ — never a common subset" do
      open_inventory_tools; find("[data-testid='bulk-start']").click
      include!(:view_goods_receipts, :create_goods_receipts)
      dialog = preview("all_grantable")
      expect(dialog).to have_css("[data-testid='bulk-differs']", visible: :visible)
      expect(dialog.find("[data-testid='bulk-preview-row-create_goods_receipts']"))
        .to have_text(I18n.t("admin.permission_roles.inventory_bulk.not_offered", names: "Beta Depot"))
      dialog.find("[data-testid='bulk-apply']").click
      expect(carried_scope_ids(:view_goods_receipts)).to eq([ alpha.id, beta.id ])
      expect(carried_scope_ids(:create_goods_receipts)).to eq([ alpha.id ])
    end

    it "never offers Branch warehouse to a non-owner" do
      open_inventory_tools; find("[data-testid='bulk-start']").click
      include!(:view_goods_receipts)
      find("[data-testid='bulk-choose']").click
      expect(bulk_dialog.find("[data-testid='bulk-kind-branch_warehouse']")).to be_disabled
      expect(bulk_dialog).to have_text(I18n.t("admin.permission_roles.warehouse_scope.branch_owner_only"))
    end
  end

  it "works in Arabic (RTL) on a phone-sized screen" do
    owner.update!(preferred_locale: "ar")
    page.current_window.resize_to(390, 844)
    visit_role
    open_inventory_tools; find("[data-testid='bulk-start']").click
    include!(:create_goods_receipts)
    dialog = preview("all_grantable")
    expect(dialog).to have_text(I18n.t("admin.permission_roles.inventory_bulk.col_proposed", locale: :ar))
    dialog.find("[data-testid='bulk-apply']").click
    expect(carried_scope_ids(:create_goods_receipts)).to eq([ alpha.id, beta.id ])
    expect(page.evaluate_script("document.documentElement.scrollWidth > window.innerWidth + 1")).to be(false)
  ensure
    page.current_window.resize_to(1400, 1000)
  end
end
