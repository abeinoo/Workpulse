require "rails_helper"

# P6.4–P6.6 (2026-11-29): what Role Edit renders for bulk scope, the safety
# workflows and accessibility — pinned at the HTML level (behaviour is in the
# system specs). The submitted fields and the server's decisions are
# unchanged; errors only gain the permissions they concern (as details).
RSpec.describe "Role Edit — bulk scope, safety and accessibility markup (P6.4–P6.6)", type: :request do
  include PermissionRolesHelper

  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:alpha)   { business.warehouses.create!(name: "Alpha Store") }
  let!(:beta)    { business.warehouses.create!(name: "Beta Store") }
  let!(:role) do
    inventory_role!(business, name: "Clerks", permissions: %w[view_goods_receipts create_goods_receipts view_employees], warehouses: [ alpha ])
  end

  # A non-owner role editor whose scopes reach only Alpha (and who holds every
  # permission of `role`, so the role is theirs to edit).
  def narrow_editor
    narrow = inventory_role!(business, name: "Admins", permissions: %w[manage_roles view_employees view_goods_receipts create_goods_receipts],
                                       warehouses: [ alpha ])
    create(:user, business: business).tap { _1.update_column(:permission_role_id, narrow.id) }
  end

  def doc = Nokogiri::HTML(response.body)
  def form = doc.at_css("form#permission-role-form")
  def json(attr) = JSON.parse(form["data-#{attr}"])
  def t(...) = I18n.t(...)

  def save(permissions:, scopes:, warehouses: {})
    patch admin_permission_role_path(role), params: { permission_role: {
      name: role.name, permissions: [ "", *permissions ], permission_scopes: scopes,
      warehouse_scopes: warehouses.transform_values { |ids| [ "", *ids.map(&:to_s) ] }
    } }
  end

  describe "a refused save" do
    before { sign_in owner }

    before do
      save(permissions: %w[view_goods_receipts create_goods_receipts confirm_goods_receipts view_employees],
           scopes: { "view_goods_receipts" => "selected_warehouses", "create_goods_receipts" => "selected_warehouses" },
           warehouses: { "view_goods_receipts" => [ alpha.id ], "create_goods_receipts" => [ alpha.id ] })
    end

    it "keeps the server's message and also shows it on the affected row, linked from the top" do
      expect(response).to have_http_status(:unprocessable_content)
      message = t("admin.permission_roles.errors.warehouse_scope.required", permissions: t("admin.permission_roles.permissions.confirm_goods_receipts"))
      expect(doc.at_css(".form-error").text).to include(message) # the general list, unchanged
      row_error = doc.at_css("[data-testid='permission-error-confirm_goods_receipts']")
      expect(row_error.text.squish).to eq(message)
      box = doc.at_css("#perm_confirm_goods_receipts")
      expect(box["aria-invalid"]).to eq("true")
      expect(box["aria-describedby"]).to eq("perm-error-confirm_goods_receipts")
      link = doc.at_css("[data-testid='permission-form-error-link-confirm_goods_receipts']")
      expect(link["data-section"]).to eq("inventory_goods_receiving")
      expect(doc.at_css("[data-testid='section-nav-error-goods_receiving']")).to be_present
      # 2026-12-06: the editor opens on the area holding the refused permission.
      expect(doc.at_css("#inventory_goods_receiving")["hidden"]).to be_nil
      expect(doc.css("[data-role-editor-panel]:not([hidden])").map { _1["id"] }).to eq(%w[inventory_goods_receiving])
      expect(doc.at_css("[data-testid='permission-error-create_goods_receipts']")).to be_nil
    end

    it "re-renders as unsaved, comparing with the role AS SAVED (not the refused input)" do
      expect(form["data-permission-role-form-initially-dirty-value"]).to eq("true")
      snapshot = json("permission-role-review-snapshot-value")
      expect(snapshot["permissions"]).to contain_exactly("view_goods_receipts", "create_goods_receipts", "view_employees")
      expect(snapshot["permissions"]).not_to include("confirm_goods_receipts")
      expect(form["data-permission-role-form-discard-url-value"]).to eq(edit_admin_permission_role_path(role))
    end
  end

  it "shows a refusal from the warehouse scope save on its row too (message unchanged)" do
    sign_in narrow_editor
    save(permissions: %w[view_goods_receipts create_goods_receipts view_employees],
         scopes: { "view_goods_receipts" => "selected_warehouses", "create_goods_receipts" => "selected_warehouses" },
         warehouses: { "view_goods_receipts" => [ alpha.id ], "create_goods_receipts" => [ beta.id ] })
    expect(response).to have_http_status(:unprocessable_content)
    message = t("admin.permission_roles.errors.warehouse_scope.outside_reach", permission: t("admin.permission_roles.permissions.create_goods_receipts"))
    expect(doc.at_css(".form-error").text).to include(message)
    expect(doc.at_css("[data-testid='permission-error-create_goods_receipts']").text.squish).to eq(message)
    expect(OrganizationAccess::RoleWarehouseScopes.selections_for(role: role.reload)["create_goods_receipts"]).to eq([ alpha.id ])
  end

  it "names the affected permissions in the error details without changing any message" do
    invalid = business.permission_roles.new(name: "X", permissions: %w[create_goods_receipts])
    expect(invalid).not_to be_valid
    dependency = invalid.errors.objects.find { _1.attribute == :permissions }
    expect(dependency.message).to eq("'create_goods_receipts' requires 'view_goods_receipts' — please enable 'view_goods_receipts' as well")
    expect(dependency.options[:permissions]).to eq(%w[create_goods_receipts])
    required = invalid.errors.objects.find { _1.attribute == :permission_scopes }
    expect(required.options[:permissions]).to eq(%w[create_goods_receipts])
    expect(role_error_permissions(invalid).keys).to contain_exactly("create_goods_receipts")
  end

  describe "an unchanged edit" do
    before do
      sign_in owner
      get edit_admin_permission_role_path(role)
    end

    it "starts clean, with the saved snapshot as rendered (each scope as its field shows it)" do
      expect(form["data-permission-role-form-initially-dirty-value"]).to eq("false")
      expect(doc.at_css("[data-testid='discard-changes']")["disabled"]).not_to be_nil
      snapshot = json("permission-role-review-snapshot-value")
      expect(snapshot).to include("new" => false, "name" => "Clerks")
      expect(snapshot["selections"]["create_goods_receipts"]).to eq([ alpha.id.to_s ])
      expect(snapshot["scopes"]["create_goods_receipts"]).to eq("selected_warehouses")
      expect(snapshot["scopes"]["view_employees"]).to eq(role.reload.scope_for("view_employees")) # the stored value (no default, 2026-12-06)
      expect(doc.at_css("[data-testid='permission-form-errors']")).to be_nil
    end

    it "submits nothing from the dialogs, the bulk bar or the Include controls" do
      %w[role-confirm-dialog role-review-dialog bulk-dialog scope-picker inventory-bulk-bar].each do |testid|
        node = doc.at_css("[data-testid='#{testid}']")
        expect(node["data-form-ignore"]).not_to be_nil, testid
        submitted = node.css("input[name], select[name], textarea[name]").reject { _1["form"].present? }
        expect(submitted).to be_empty, testid
      end
      includes = doc.css("[data-testid^='bulk-target-'] input")
      expect(includes.map { _1["name"] }.compact).to be_empty
      expect(includes.map { _1["form"] }.uniq).to eq([ "inventory-scope-picker-detached" ])
    end

    it "offers Include only on warehouse-scoped inventory rows, separate from the grant checkbox" do
      scoped = PermissionRolesHelper::INVENTORY_DISPLAY_SECTIONS.values.flatten.select { PermissionRole.warehouse_scopable?(_1) }
      expect(doc.css("[data-testid^='bulk-target-']").map { _1["data-testid"].delete_prefix("bulk-target-") }).to match_array(scoped)
      expect(doc.at_css("[data-testid='bulk-target-manage_suppliers']")).to be_nil # business-wide
      include_box = doc.at_css("[data-testid='bulk-target-create_goods_receipts'] input")
      expect(include_box["data-bulk-perm"]).to eq("create_goods_receipts")
      expect(include_box["data-perm"]).to be_nil # never mistaken for the grant
      expect(include_box["aria-label"]).to eq(t("admin.permission_roles.inventory_bulk.include_label",
                                                 permission: t("admin.permission_roles.permissions.create_goods_receipts")))
    end

    it "gives the search box and every group / section toggle an accessible name" do
      expect(doc.at_css("[data-permission-role-form-target='searchInput']")["aria-label"]).to eq(t("admin.permission_roles.form_safety.search_label"))
      toggles = doc.css(".permission-group__toggle")
      expect(toggles.size).to eq(doc.css("[data-permission-role-form-target='group']").size)
      expect(toggles.map { _1["aria-label"] }).to all(start_with("Select all permissions in "))
      expect(toggles.map { _1["role"] }).to all(eq("switch")) # 2026-12-06: each area's on / off switch
      expect(doc.at_css("[data-group='inventory_purchasing'] .permission-group__toggle")["aria-label"])
        .to eq(t("admin.permission_roles.form_safety.select_group_named", group: t("admin.permission_roles.inventory_sections.titles.purchasing")))
    end

    it "renders the dialogs once, as native modal dialogs with names" do
      %w[role-confirm-dialog role-review-dialog bulk-dialog scope-picker].each do |testid|
        nodes = doc.css("[data-testid='#{testid}']")
        expect(nodes.size).to eq(1), testid
        expect(nodes.first.name).to eq("dialog")
        expect(nodes.first["aria-labelledby"]).to be_present
      end
      # 2026-12-06: the sidebar replaces the "Sections" jump button.
      expect(doc.at_css("[data-testid='back-to-sections']")).to be_nil
    end

    it "offers the owner the bulk Branch warehouse choice" do
      expect(doc.at_css("[data-testid='bulk-kind-branch_warehouse']")["disabled"]).to be_nil
      expect(doc.at_css("[data-testid='bulk-branch-owner-only']")).to be_nil
    end
  end

  it "never offers a non-owner the bulk Branch warehouse choice" do
    sign_in narrow_editor
    get edit_admin_permission_role_path(role)
    expect(doc.at_css("[data-testid='bulk-kind-branch_warehouse']")["disabled"]).not_to be_nil
    expect(doc.at_css("[data-testid='bulk-branch-owner-only']")).to be_present
  end

  it "snapshots a new role as empty, and discards back to New" do
    sign_in owner
    get new_admin_permission_role_path
    expect(json("permission-role-review-snapshot-value")).to include("new" => true, "permissions" => [])
    expect(form["data-permission-role-form-discard-url-value"]).to eq(new_admin_permission_role_path)
  end

  it "has every bulk and safety text in English and Arabic, with the same keys" do
    %w[inventory_bulk form_safety].each do |subtree|
      en = I18n.t("admin.permission_roles.#{subtree}", locale: :en)
      ar = I18n.t("admin.permission_roles.#{subtree}", locale: :ar)
      expect(ar.keys).to match_array(en.keys), subtree
      expect(ar.values).to all(be_present)
    end
  end
end
