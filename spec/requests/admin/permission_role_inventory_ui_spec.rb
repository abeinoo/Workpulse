require "rails_helper"

# Role Edit / role page redesign for the inventory permissions (2026-11-28).
# The UI only describes the backend's catalogue and saved data; these
# examples pin that it does so accurately (no UI-only permission).
RSpec.describe "Role screens — inventory permission UI", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Store") }
  let!(:annex)   { business.warehouses.create!(name: "Annex Store") }
  let!(:role) do
    inventory_role!(business, name: "Storekeepers",
                              permissions: %w[view_goods_receipts create_goods_receipts approve_goods_receipts view_inventory_reports],
                              permission_scopes: { "approve_goods_receipts" => "branch_warehouse" }, warehouses: [ main ])
  end

  def doc = Nokogiri::HTML(response.body)

  before { sign_in owner }

  describe "Role Edit" do
    before { get edit_admin_permission_role_path(role) }

    it "introduces the Inventory & Warehouses module once, before its first group, with the real scope rules" do
      intros = doc.css("[data-testid='inventory-module-intro']")
      expect(intros.size).to eq(1)
      expect(intros.first.text).to include(I18n.t("admin.permission_roles.inventory_module.title"),
                                           I18n.t("admin.permission_roles.inventory_module.reports"))
      expect(intros.first.at_css("[data-testid='inventory-module-owner-only']")).to be_nil # the owner may choose Branch warehouse
      # P6.1: the intro opens the module, ahead of its first display section.
      mod = doc.at_css("[data-testid='inventory-module']")
      expect(mod.at_css("[data-permission-role-form-target='group']")["data-group"]).to eq("inventory_access_catalogue")
      expect(intros.first.ancestors("[data-testid='inventory-module']").size).to eq(1)
      expect(mod.css("[data-testid='inventory-module-intro'], [data-permission-role-form-target='group']").first["data-testid"])
        .to eq("inventory-module-intro")
    end

    it "shows one area — the first the role uses — with each area's selected / total count" do
      # 2026-12-06: the two-panel editor; the others are a sidebar click away.
      shown = doc.css("[data-role-editor-panel]:not([hidden])")
      expect(shown.map { _1["data-group"] }).to eq(%w[inventory_reports])
      expect(doc.at_css("[data-group='inventory_goods_receiving']")["hidden"]).not_to be_nil
      expect(doc.at_css("[data-group='payroll']")["hidden"]).not_to be_nil
      expect(doc.at_css("[data-testid='group-count-inventory_goods_receiving']").text.squish)
        .to eq(I18n.t("admin.permission_roles.form.group_count", selected: 3, total: 5))
    end

    it "labels every inventory permission with what it lets the holder do, and what requires it" do
      expect(doc.at_css("[data-testid='capability-approve_goods_receipts']").text.squish).to eq(I18n.t("admin.permission_roles.capabilities.approve"))
      expect(doc.at_css("[data-testid='capability-view_inventory_reports']").text.squish).to eq(I18n.t("admin.permission_roles.capabilities.report"))
      expect(doc.at_css("[data-testid='capability-create_goods_receipts']").text.squish).to eq(I18n.t("admin.permission_roles.capabilities.operate"))
      expect(doc.at_css("[data-testid='capability-confirm_goods_receipts']").text.squish).to eq(I18n.t("admin.permission_roles.capabilities.post"))
      expect(doc.at_css("[data-testid='capability-confirm_stock_issues']").text.squish).to eq(I18n.t("admin.permission_roles.capabilities.post"))
      expect(doc.at_css("[data-testid='permission-card-approve_stock_transfers']").text).to include("Approve Stock Transfers")
      expect(doc.at_css("[data-testid='permission-card-approve_stock_transfers']").text).not_to include("Post Stock Movement")
      required_by = doc.at_css("[data-testid='required-by-view_goods_receipts']").text
      expect(required_by).to include(I18n.t("admin.permission_roles.permissions.create_goods_receipts"))
    end

    it "searches by name, description and key" do
      card = doc.at_css("[data-testid='permission-card-approve_goods_receipts']")
      expect(card["data-perm-name"]).to include("approve_goods_receipts",
                                                I18n.t("admin.permission_roles.permissions.approve_goods_receipts").downcase)
    end

    it "has an unsaved-changes indicator, hidden until something changes" do
      expect(doc.at_css("[data-testid='unsaved-changes']")["hidden"]).not_to be_nil
    end

    it "states the owner-only Branch warehouse rule to a non-owner editor" do
      admin_role = inventory_role!(business, name: "Admins", permissions: %w[manage_roles view_goods_receipts create_goods_receipts
                                                                              approve_goods_receipts view_inventory_reports], warehouses: [ main ])
      sign_in create(:user, business: business).tap { |u| u.update_column(:permission_role_id, admin_role.id) }
      in_reach = inventory_role!(business, name: "Readers", permissions: %w[view_goods_receipts], warehouses: [ main ])
      get edit_admin_permission_role_path(in_reach)
      expect(doc.at_css("[data-testid='inventory-module-owner-only']")).to be_present
    end

    it "renders in Arabic (RTL) with the module texts translated" do
      owner.update!(preferred_locale: "ar")
      get edit_admin_permission_role_path(role)
      expect(doc.at_css("html")["dir"]).to eq("rtl")
      expect(doc.at_css("[data-testid='inventory-module-intro']").text).to include(I18n.t("admin.permission_roles.inventory_module.title", locale: :ar))
    end
  end

  describe "the role page's inventory summary" do
    it "answers what the role can do, where, approvals, reports, exports and restrictions — from saved data" do
      get admin_permission_role_path(role)
      summary = doc.at_css("[data-testid='inventory-summary']")
      expect(summary).to be_present
      expect(summary.at_css("[data-testid='inventory-summary-reports'] dd").text.squish).to eq(I18n.t("admin.permission_roles.inventory_summary.yes"))
      expect(summary.at_css("[data-testid='inventory-summary-exports'] dd").text.squish).to eq(I18n.t("admin.permission_roles.inventory_summary.no"))
      expect(summary.at_css("[data-testid='inventory-summary-approvals'] dd").text)
        .to include(I18n.t("admin.permission_roles.permissions.approve_goods_receipts"))
      expect(summary.at_css("[data-testid='inventory-summary-row-create_goods_receipts']").text).to include("Main Store")
      expect(summary.at_css("[data-testid='inventory-summary-row-create_goods_receipts']").text).not_to include("Annex Store")
      expect(summary.at_css("[data-testid='inventory-summary-row-approve_goods_receipts']").text)
        .to include(I18n.t("admin.permission_roles.warehouse_scope.options.branch_warehouse"))
      expect(summary.at_css("[data-testid='inventory-summary-restrictions']").text)
        .to include(I18n.t("admin.permission_roles.inventory_summary.restriction_no_exports"))
    end

    it "counts warehouses a non-owner viewer cannot see instead of naming them" do
      viewer_role = inventory_role!(business, name: "Viewers", permissions: %w[manage_roles view_goods_receipts create_goods_receipts
                                                                               approve_goods_receipts view_inventory_reports], warehouses: [ annex ])
      sign_in create(:user, business: business).tap { |u| u.update_column(:permission_role_id, viewer_role.id) }
      get admin_permission_role_path(role)
      row = doc.at_css("[data-testid='inventory-summary-row-create_goods_receipts']")
      expect(row).to be_present
      expect(row.text).not_to include("Main Store")
      expect(row.text).to include(I18n.t("admin.permission_roles.warehouse_scope.hidden_count", count: 1))
    end

    it "says so when the role has no inventory permission" do
      plain = business.permission_roles.create!(name: "HR", permissions: %w[view_employees])
      get admin_permission_role_path(plain)
      expect(doc.at_css("[data-testid='inventory-summary-none']")).to be_present
    end
  end
end
