require "rails_helper"

# Retired inventory permissions (owner decision 2026-11-28, replacing "keep
# read-only"): manage_stock_receipts, manage_stock_issues, access_all_warehouses
# and manage_warehouse_access grant nothing, are never offered, never kept on
# a role, never granted again — and roles still holding one are cleaned by
# OrganizationAccess::RetiredPermissionCleanup (transactional, audited, run
# only with the owner's approval). Active permissions and scopes are untouched.
RSpec.describe "Retired inventory permissions", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:other_owner) { create(:user, :owner, business: other) }
  let!(:main)    { business.warehouses.create!(name: "Main") }
  let!(:annex)   { business.warehouses.create!(name: "Annex") }
  let!(:product) { business.products.create!(name: "Widget", sku: "W-1", initial_cost_price: 0, average_cost_price: 0) }
  let(:retired)  { PermissionRole::RETIRED_PERMISSIONS }

  # A role saved before the retirement: active view_goods_receipts (Selected: Main)
  # and create_goods_receipts (Selected: Main, Annex), plus retired values with
  # stored scope values and a stored selection row — written to the columns,
  # as no form can create them.
  def legacy_role!(owning = business, warehouse = main, name: "Old storekeepers")
    inventory_role!(owning, name: name, permissions: %w[view_goods_receipts create_goods_receipts], warehouses: [ warehouse ]).tap do |role|
      role.update_columns(permissions: role.permissions + %w[manage_stock_receipts manage_stock_issues access_all_warehouses],
                          permission_scopes: role.permission_scopes.merge("manage_stock_receipts" => "selected_warehouses",
                                                                          "access_all_warehouses" => "business"))
      PermissionRoleWarehouseScope.insert_all!([ { business_id: owning.id, permission_role_id: role.id, permission: "manage_stock_receipts",
                                                   warehouse_id: warehouse.id, created_at: Time.current, updated_at: Time.current } ])
    end
  end
  let!(:role) { legacy_role!.tap { |r| select_warehouses!(r, [ main, annex ], permissions: %w[create_goods_receipts]) } }

  def rows(r = role) = PermissionRoleWarehouseScope.where(permission_role_id: r.id).order(:permission, :warehouse_id).pluck(:permission, :warehouse_id)
  def active_snapshot(r = role)
    r.reload
    { permissions: r.permissions - retired, scopes: r.permission_scopes.except(*retired), rows: rows(r).reject { retired.include?(_1.first) } }
  end

  describe "the catalogue" do
    it "lists exactly the retired permissions: in no group, never valid, never scoped, never preset, checked by no code" do
      expect(retired).to contain_exactly("manage_stock_receipts", "manage_stock_issues", "access_all_warehouses", "manage_warehouse_access",
                                         "view_inventory", "manage_product_availability") # the last two: 2026-11-29
      retired.each do |perm|
        expect(PermissionRole::ALL_PERMISSIONS).not_to include(perm)
        expect(PermissionRole.warehouse_scopable?(perm)).to be(false)
        expect(PermissionRole::PERMISSION_DEPENDENCIES).not_to have_key(perm)
        expect(PermissionRole::DEFAULT_PERMISSIONS_BY_ROLE_TYPE.values.flatten).not_to include(perm)
      end
      live = ->(file) { File.readlines(file).reject { _1.lstrip.start_with?("#", "<%#") }.join }
      # Only the catalogue (which lists them) and the data step that reads stored
      # roles to report and grant replacements may name them.
      data_step = %w[organization_access/permission_role.rb organization_access/legacy_inventory_permission_migration.rb]
      code = Dir[Rails.root.join("app/**/*.{rb,erb}")].reject { |file| data_step.any? { file.end_with?(_1) } }
      expect(code.select { |file| retired.any? { live.call(file).match?(/\b#{_1}\b/) } }).to be_empty
      expect(PermissionRole::ALL_PERMISSIONS.size).to eq(162) # +4 catalogue, +4 views, -2 retired (2026-11-29), +1 DEC-1, +1 export_employee_id_documents
    end
  end

  describe "a role still holding them (before the cleanup)" do
    let(:holder) { create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) } }

    it "grants nothing through them — only the active permissions work" do
      draft = business.goods_receipts.build(warehouse: main, received_on: Date.current, funding_source_kind: "supplier_credit", created_by: owner)
      draft.items.build(product: product, quantity: 1, unit_cost: 5)
      draft.save!

      expect(GoodsReceiptPolicy.new(holder, draft).void?).to be(false)
      expect(GoodsReceiptPolicy.new(holder, draft).approve?).to be(false)
      expect(StockIssuePolicy.new(holder, StockIssue).create?).to be(false)
      expect(holder.inventory_warehouse_ids(:view_goods_receipts)).to eq([ main.id ]) # no "all warehouses"
      expect(GoodsReceiptPolicy.new(holder, GoodsReceipt).create?).to be(true) # create_goods_receipts (active)
    end

    it "shows no retired permission and no legacy section on Role Edit or the role page" do
      sign_in owner
      [ edit_admin_permission_role_path(role), admin_permission_role_path(role) ].each do |path|
        get path
        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("legacy-permissions")
        retired.each do |perm|
          expect(response.body).not_to include(%(value="#{perm}"))
          # The label alone — "View Inventory" is part of the active "View Inventory Reports".
          label = I18n.t("admin.permission_roles.permissions.#{perm}", default: perm)
          expect(response.body).not_to match(/#{Regexp.escape(label)}(?! Reports)/), perm
        end
      end
    end

    it "loses them — values, scope values and selection rows — on the next Role Edit save, keeping every active permission and scope" do
      before = active_snapshot
      sign_in owner
      patch admin_permission_role_path(role), params: { permission_role: {
        name: "Old storekeepers", permissions: %w[view_goods_receipts create_goods_receipts], permission_scopes: before[:scopes],
        warehouse_scopes: { "view_goods_receipts" => [ "", main.id.to_s ], "create_goods_receipts" => [ "", main.id.to_s, annex.id.to_s ] }
      } }

      expect(response).to redirect_to(admin_permission_role_path(role))
      role.reload
      expect(role.permissions & retired).to be_empty
      expect(role.permission_scopes.keys & retired).to be_empty
      expect(rows.map(&:first) & retired).to be_empty
      expect(active_snapshot).to eq(before)
      expect(AuditLog.where(auditable: role, action: "inventory_permissions_update").last.metadata["revoked"])
        .to eq(%w[access_all_warehouses manage_stock_issues manage_stock_receipts])
    end
  end

  describe "they cannot be granted again" do
    it "drops them from forged requests by the owner (create and update) — and from service and model calls" do
      sign_in owner
      post admin_permission_roles_path, params: { permission_role: {
        name: "Forged", permissions: %w[view_goods_receipts] + retired, permission_scopes: { "view_goods_receipts" => "branch_warehouse",
                                                                                       "manage_stock_receipts" => "selected_warehouses" }
      } }
      forged = PermissionRole.find_by!(name: "Forged")
      expect(forged.permissions).to eq(%w[view_goods_receipts])
      expect(forged.permission_scopes).to eq("view_goods_receipts" => "branch_warehouse")

      plain = inventory_role!(business, name: "Plain", permissions: %w[view_goods_receipts], warehouses: [ main ])
      patch admin_permission_role_path(plain), params: { permission_role: {
        name: "Plain", permissions: %w[view_goods_receipts manage_stock_issues manage_warehouse_access],
        permission_scopes: { "view_goods_receipts" => "selected_warehouses" }, warehouse_scopes: { "view_goods_receipts" => [ "", main.id.to_s ] }
      } }
      expect(plain.reload.permissions).to eq(%w[view_goods_receipts])

      expect(business.permission_roles.create!(name: "Console", permissions: %w[view_employees] + retired).permissions).to eq(%w[view_employees])
    end

    it "drops them from a non-owner's forged request too" do
      admin_role = inventory_role!(business, name: "Admins", permissions: %w[manage_roles view_goods_receipts], warehouses: [ main ])
      admin = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, admin_role.id) }
      target = inventory_role!(business, name: "Target", permissions: %w[view_goods_receipts], warehouses: [ main ])
      sign_in admin
      patch admin_permission_role_path(target), params: { permission_role: {
        name: "Target", permissions: %w[view_goods_receipts manage_stock_receipts],
        permission_scopes: { "view_goods_receipts" => "selected_warehouses" }, warehouse_scopes: { "view_goods_receipts" => [ "", main.id.to_s ] }
      } }
      expect(target.reload.permissions).to eq(%w[view_goods_receipts])
    end

    it "never offers them in Role Edit" do
      sign_in owner
      get new_admin_permission_role_path
      checkboxes = Nokogiri::HTML(response.body).css("input[type='checkbox'][name='permission_role[permissions][]']").map { _1["value"] }
      expect(checkboxes & retired).to be_empty
    end
  end

  describe OrganizationAccess::RetiredPermissionCleanup do
    let!(:foreign_role) { legacy_role!(other, other.warehouses.create!(name: "Far"), name: "Far storekeepers") }
    let!(:rows_only_role) do
      inventory_role!(business, name: "Rows only", permissions: %w[view_goods_receipts], warehouses: [ main ]).tap do |r|
        PermissionRoleWarehouseScope.insert_all!([ { business_id: business.id, permission_role_id: r.id, permission: "manage_stock_issues",
                                                     warehouse_id: annex.id, created_at: Time.current, updated_at: Time.current } ])
      end
    end
    let!(:clean_role) { inventory_role!(business, name: "Clean", permissions: %w[view_goods_receipts], warehouses: [ annex ]) }

    def full_snapshot = PermissionRole.order(:id).map { |r| [ r.id, r.attributes.except("updated_at"), rows(r) ] }

    it "reports every affected role and record, read-only" do
      before = full_snapshot
      report = described_class.report
      expect(report.map(&:role_id)).to contain_exactly(role.id, foreign_role.id, rows_only_role.id)
      entry = report.find { _1.role_id == role.id }
      expect(entry.permissions).to contain_exactly("manage_stock_receipts", "manage_stock_issues", "access_all_warehouses")
      expect(entry.scopes).to eq("manage_stock_receipts" => "selected_warehouses", "access_all_warehouses" => "business")
      expect(entry.scope_rows).to eq([ [ "manage_stock_receipts", main.id ] ])
      expect(report.find { _1.role_id == rows_only_role.id }.scope_rows).to eq([ [ "manage_stock_issues", annex.id ] ])
      expect(full_snapshot).to eq(before)
    end

    it "removes exactly the retired values, scope values and rows — active data, other roles and audit history untouched — audited per role" do
      AuditLog.create!(actor: owner, business: business, auditable: role, action: "historical_entry", changes_json: {}, metadata: {})
      active_before = [ role, foreign_role, rows_only_role, clean_role ].to_h { [ _1.id, active_snapshot(_1) ] }
      clean_before  = clean_role.reload.attributes.except("updated_at")

      result = described_class.call!
      expect(result).to be_ok
      expect(result.entries.map(&:role_id)).to contain_exactly(role.id, foreign_role.id, rows_only_role.id)

      [ role, foreign_role, rows_only_role, clean_role ].each do |r|
        r.reload
        expect(r.permissions & retired).to be_empty
        expect(r.permission_scopes.keys & retired).to be_empty
        expect(rows(r).map(&:first) & retired).to be_empty
        expect(active_snapshot(r)).to eq(active_before[r.id])
      end
      expect(clean_role.reload.attributes.except("updated_at")).to eq(clean_before)
      expect(AuditLog.where(action: "historical_entry")).to exist

      entry = AuditLog.find_by!(auditable: role, action: described_class::AUDIT_ACTION)
      expect(entry.actor).to eq(owner)
      expect(entry.metadata).to include("system_cleanup" => true, "removed_scope_rows" => [ [ "manage_stock_receipts", main.id ] ])
      expect(AuditLog.find_by!(auditable: foreign_role, action: described_class::AUDIT_ACTION).actor).to eq(other_owner)

      expect(described_class.report).to be_empty # idempotent
      expect(described_class.call!.entries).to be_empty
    end

    it "is transactional: a failure on any role rolls the whole cleanup back" do
      before = full_snapshot
      allow(AuditLog).to receive(:create!).and_wrap_original do |original, *args, **kwargs|
        raise ActiveRecord::RecordInvalid, AuditLog.new if kwargs[:action] == described_class::AUDIT_ACTION && kwargs[:auditable] == foreign_role

        original.call(*args, **kwargs)
      end

      result = described_class.call!
      expect(result).not_to be_ok
      expect(full_snapshot).to eq(before)
      expect(AuditLog.where(action: described_class::AUDIT_ACTION)).to be_empty
    end
  end
end
