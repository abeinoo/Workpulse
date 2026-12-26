require "rails_helper"

# P6.1 (2026-11-28): Role Edit shows the inventory permissions in seven
# workflow sections with a section navigation. Display only — the catalogue
# (PermissionRole::PERMISSION_GROUPS), keys, dependencies, scopes and saving
# are unchanged; these examples pin the grouping and that the form still
# submits exactly the same fields.
RSpec.describe "Role Edit — inventory display sections (P6.1)", type: :request do
  include PermissionRolesHelper

  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Store") }

  let(:catalogue) { PermissionRole::PERMISSION_GROUPS.values_at(*PermissionRolesHelper::INVENTORY_GROUPS).flatten }
  let(:sections)  { PermissionRolesHelper::INVENTORY_DISPLAY_SECTIONS }

  let(:expected_sections) do
    { access_catalogue: %w[view_warehouses manage_warehouses view_products manage_products view_suppliers manage_suppliers
                           manage_inventory],
      reports: %w[view_inventory_reports view_stock_valuation],
      goods_receiving: %w[view_goods_receipts create_goods_receipts approve_goods_receipts confirm_goods_receipts void_goods_receipts],
      purchasing: %w[view_purchase_requests create_purchase_requests approve_purchase_requests manage_purchase_request_advances
                     confirm_purchase_request_advances],
      stock_issues: %w[view_stock_issues create_stock_issues approve_stock_issues confirm_stock_issues cancel_stock_issues
                       void_stock_issues quick_issue_stock],
      stock_transfers: %w[view_stock_transfers create_stock_transfers edit_pending_stock_transfers approve_stock_transfers
                          reject_stock_transfers cancel_stock_transfers dispatch_stock_transfers receive_stock_transfers
                          resolve_stock_transfer_discrepancies self_approve_stock_transfers manage_stock_transfers],
      counts_adjustments: %w[view_stock_count_reports manage_stock_counts post_stock_counts view_stock_adjustments] }
  end

  def doc = Nokogiri::HTML(response.body)
  def section_of(perm) = doc.at_css("[data-testid='permission-card-#{perm}']").ancestors("[data-permission-role-form-target='group']").first

  before { sign_in owner }

  describe "the display map" do
    it "puts all 41 inventory permissions in the approved sections, each exactly once, none missing" do
      expect(sections.keys).to eq(expected_sections.keys)
      expected_sections.each { |section, perms| expect(sections[section]).to match_array(perms), section.to_s }
      flat = sections.values.flatten
      expect(flat.size).to eq(41)
      expect(flat.uniq.size).to eq(41)
      expect(flat).to match_array(catalogue)
    end

    it "leaves the catalogue untouched: same groups, same keys, all still valid permissions" do
      expect(PermissionRole::PERMISSION_GROUPS.keys).to include(:inventory, :stock_issues, :stock_transfers)
      expect(catalogue.size).to eq(41)
      expect(catalogue - PermissionRole::ALL_PERMISSIONS).to be_empty
      expect(PermissionRole::ALL_PERMISSIONS.size).to eq(162) # + self_approve_stock_transfers (DEC-1), + export_employee_id_documents
    end

    it "keeps manage_stock_transfers last in Stock Transfers" do
      expect(sections[:stock_transfers].last).to eq("manage_stock_transfers")
    end
  end

  describe "the page" do
    let!(:role) do
      inventory_role!(business, name: "Storekeepers",
                                permissions: %w[view_goods_receipts create_goods_receipts approve_goods_receipts view_suppliers
                                                view_stock_transfers],
                                permission_scopes: { "approve_goods_receipts" => "branch_warehouse" }, warehouses: [ main ])
    end

    before { get edit_admin_permission_role_path(role) }

    it "renders every inventory permission once, inside its display section, and no catalogue inventory group" do
      expected_sections.each do |section, perms|
        perms.each do |perm|
          expect(doc.css("[data-testid='permission-card-#{perm}']").size).to eq(1), perm
          expect(doc.css("input[type='checkbox'][name='permission_role[permissions][]'][value='#{perm}']").size).to eq(1), perm
          expect(section_of(perm)["data-group"]).to eq("inventory_#{section}"), perm
        end
      end
      %w[inventory stock_issues stock_transfers].each { expect(doc.at_css("[data-group='#{_1}']")).to be_nil }
      expect(doc.at_css("[data-permission-role-form-target='group'][data-group='payroll']")).to be_present # other groups as before
    end

    it "submits the same fields as before: permission checkboxes and per-permission scope fields" do
      expect(doc.at_css("select[name='permission_role[permission_scopes][create_goods_receipts]']")).to be_present
      expect(doc.css("input[name='permission_role[warehouse_scopes][create_goods_receipts][]']")).to be_present
      expect(doc.at_css("select[name='permission_role[permission_scopes][manage_suppliers]']")).to be_nil # business-wide
    end

    it "navigates the seven sections in order, each with its translated name and selected / total count" do
      links = doc.css("[data-testid='inventory-section-nav'] a")
      expect(links.map { _1["data-section"] }).to eq(expected_sections.keys.map { "inventory_#{_1}" })
      links.zip(expected_sections.keys).each do |link, section|
        expect(link["href"]).to eq("#inventory_#{section}")
        expect(doc.at_css("section#inventory_#{section}[data-permission-role-form-target='group']")).to be_present
        expect(link.text).to include(I18n.t("admin.permission_roles.inventory_sections.titles.#{section}"))
      end
      counts = expected_sections.keys.to_h { [ _1, doc.at_css("[data-testid='section-nav-count-#{_1}']").text.squish ] }
      expect(counts).to eq(access_catalogue: "1/7", reports: "0/2", goods_receiving: "3/5", purchasing: "0/5",
                           stock_issues: "0/7", stock_transfers: "1/11", counts_adjustments: "0/4")
      expect(doc.at_css("[data-testid='group-count-inventory_goods_receiving']").text.squish)
        .to eq(I18n.t("admin.permission_roles.form.group_count", selected: 3, total: 5))
      # 2026-12-06: one area at a time — the first one the role uses (sidebar order).
      expect(doc.at_css("#inventory_access_catalogue")["hidden"]).to be_nil
      expect(doc.at_css("#inventory_goods_receiving")["hidden"]).not_to be_nil
      expect(doc.at_css("#inventory_purchasing")["hidden"]).not_to be_nil
      expect(doc.at_css("[data-testid='section-nav-access_catalogue']")["aria-current"]).to eq("true")
    end

    it "shows no missing-scope warning when every selected scoped permission has a valid scope" do
      expected_sections.each_key { expect(doc.at_css("[data-testid='section-nav-warning-#{_1}']")["hidden"]).not_to be_nil, _1.to_s }
    end

    it "marks Manage Inventory as Broad and Transitional, apart from the rest of Access & Catalogue" do
      broad = doc.at_css("[data-testid='inventory-broad-permissions']")
      expect(broad.ancestors("[data-permission-role-form-target='group']").first["data-group"]).to eq("inventory_access_catalogue")
      expect(broad.at_css("[data-testid='permission-card-manage_inventory']")).to be_present
      expect(broad.css(".permission-card").size).to eq(1)
      expect(doc.at_css("[data-testid='permission-badge-manage_inventory-broad']").text.squish).to eq("Broad")
      expect(doc.at_css("[data-testid='permission-badge-manage_inventory-transitional']").text.squish).to eq("Transitional")
      expect(broad.text).to include(I18n.t("admin.permission_roles.inventory_sections.broad.title"))
    end

    it "marks manage_stock_transfers as Older and shows it last in Stock Transfers" do
      cards = doc.css("#inventory_stock_transfers .permission-card")
      expect(cards.last["data-testid"]).to eq("permission-card-manage_stock_transfers")
      expect(doc.at_css("[data-testid='permission-badge-manage_stock_transfers-legacy']").text.squish).to eq("Older")
    end

    it "opens Stock Transfers with the one-permission rule, and adds the Reports and Counts notes — none adds a permission" do
      transfers = doc.at_css("[data-testid='inventory-section-note-stock_transfers']")
      # P6.3: the explanation names each rule with the same tag the rows carry.
      %w[both source destination].each do |endpoint|
        expect(transfers.at_css("[data-testid='transfer-rule-#{endpoint}'] [data-endpoint='#{endpoint}']")).to be_present
        expect(transfers.text).to include(I18n.t("admin.permission_roles.inventory_sections.transfer_rules.#{endpoint}"))
      end
      expect(transfers.next_element["class"]).to include("permission-group__perms") # before the first row
      reports = doc.at_css("[data-testid='inventory-section-note-reports']").text
      expect(reports).to include(I18n.t("admin.permission_roles.permissions.export_reports"), I18n.t("admin.permission_roles.groups.reports"))
      counts = doc.at_css("[data-testid='inventory-section-note-counts_adjustments']").text
      expect(counts).to include(I18n.t("admin.permission_roles.permissions.manage_inventory"))
      %w[stock_transfers reports counts_adjustments].each do |section|
        expect(doc.at_css("[data-testid='inventory-section-note-#{section}'] input")).to be_nil
      end
      expect(doc.css("[data-testid='inventory-section-reports'] .permission-card").size).to eq(2) # export_reports is not added here
    end

    it "keeps the search text on every row (search finds permissions across all sections)" do
      expected_sections.values.flatten.each do |perm|
        expect(doc.at_css("[data-testid='permission-card-#{perm}']")["data-perm-name"]).to include(perm)
      end
    end
  end

  describe "the missing-scope warning" do
    let!(:role) do
      inventory_role!(business, name: "Half set", permissions: %w[view_goods_receipts create_goods_receipts approve_stock_issues
                                                                    view_stock_issues view_suppliers], warehouses: [ main ])
    end

    it "flags a section whose selected scoped permission has no scope, or Selected warehouses with none ticked" do
      role.update_column(:permission_scopes, role.permission_scopes.except("create_goods_receipts"))
      select_warehouses!(role, [], permissions: %w[approve_stock_issues])
      get edit_admin_permission_role_path(role)

      warned = expected_sections.keys.reject { doc.at_css("[data-testid='section-nav-warning-#{_1}']")["hidden"] }
      expect(warned).to contain_exactly(:goods_receiving, :stock_issues)
      expect(doc.at_css("[data-testid='section-nav-goods_receiving']")["class"]).to include("permission-section-nav__link--missing")
      expect(doc.at_css("[data-testid='section-nav-warning-goods_receiving']").text)
        .to include(I18n.t("admin.permission_roles.inventory_sections.missing_scope"))
    end

    it "computes the same from the helper, ignoring unselected and business-wide permissions" do
      role.update_column(:permission_scopes, role.permission_scopes.except("create_goods_receipts"))
      expect(inventory_section_missing_scopes(role.reload, %w[create_goods_receipts confirm_goods_receipts manage_products], {}))
        .to eq(%w[create_goods_receipts])
    end
  end

  describe "translations" do
    it "has every section name, note and badge in English and Arabic" do
      keys = expected_sections.keys.map { "titles.#{_1}" } +
             %w[nav_label missing_scope notes.reports_exports transfer_rules.both notes.adjustments
                broad.title broad.hint badges.broad badges.transitional badges.legacy]
      keys.each do |key|
        %i[en ar].each do |locale|
          expect(I18n.exists?("admin.permission_roles.inventory_sections.#{key}", locale)).to be(true), "#{locale} #{key}"
        end
      end
    end

    it "renders the sections, notes and navigation in Arabic, right to left" do
      owner.update!(preferred_locale: "ar")
      role = inventory_role!(business, name: "Readers", permissions: %w[view_goods_receipts], warehouses: [ main ])
      get edit_admin_permission_role_path(role)
      expect(doc.at_css("html")["dir"]).to eq("rtl")
      nav = doc.at_css("[data-testid='inventory-section-nav']")
      expect(nav["aria-label"]).to eq(I18n.t("admin.permission_roles.inventory_sections.nav_label", locale: :ar))
      expect(nav.text).to include(I18n.t("admin.permission_roles.inventory_sections.titles.stock_transfers", locale: :ar))
      expect(doc.at_css("[data-testid='section-nav-count-access_catalogue']")["dir"]).to eq("ltr")
      expect(doc.at_css("[data-testid='inventory-section-note-stock_transfers']").text)
        .to include(I18n.t("admin.permission_roles.inventory_sections.transfer_rules.both", locale: :ar))
      expect(doc.at_css("[data-testid='permission-badge-manage_inventory-transitional']").text.squish).to eq("انتقالية")
    end
  end

  it "saves a role through the regrouped form exactly as before" do
    role = inventory_role!(business, name: "Savers", permissions: %w[view_goods_receipts], warehouses: [ main ])
    patch admin_permission_role_path(role), params: { permission_role: {
      name: role.name, permissions: [ "", "view_goods_receipts", "create_goods_receipts" ],
      permission_scopes: { "view_goods_receipts" => "selected_warehouses", "create_goods_receipts" => "selected_warehouses" },
      warehouse_scopes: { "view_goods_receipts" => [ "", main.id.to_s ], "create_goods_receipts" => [ "", main.id.to_s ] }
    } }
    expect(response).to redirect_to(admin_permission_role_path(role))
    expect(role.reload.permissions).to contain_exactly("view_goods_receipts", "create_goods_receipts")
    expect(OrganizationAccess::RoleWarehouseScopes.selections_for(role: role)["create_goods_receipts"]).to eq([ main.id ])
  end
end
