require "rails_helper"

# Owner decision 2026-11-29: view_inventory and manage_product_availability
# are RETIRED — permanently. They are in PermissionRole::RETIRED_PERMISSIONS:
# never offered, never valid, never honoured by any check, dropped on every
# save. Their explicit replacements: one View per screen (Products,
# Suppliers, Goods Receipts, Purchase Requests, Stock Adjustments, Stock
# Count Reports, Stock Transfers, Stock Valuation), View Warehouses for the
# Warehouses pages, and Manage Warehouses for product availability. Stored
# data is removed only by the approved cleanup; these examples run it only in
# the test database.
RSpec.describe "Retired view_inventory / manage_product_availability and their replacements", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Store", kind: "central") }
  let!(:annex)   { business.warehouses.create!(name: "Annex Store", kind: "central") }
  let!(:product) { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 12) }
  let(:other)        { create(:business) }
  let!(:other_house) { other.warehouses.create!(name: "Foreign Store", kind: "central") }
  let(:keys)         { %w[view_inventory manage_product_availability] }

  def user(*perms, warehouses: [ main ]) = user_with_stock_permissions(business, *perms, warehouses: warehouses)
  def refused! = expect(response).to(redirect_to(root_path))
  def doc = Nokogiri::HTML(response.body)
  def rows(role) = PermissionRoleWarehouseScope.where(permission_role_id: role.id).order(:permission, :warehouse_id).pluck(:permission, :warehouse_id)

  def receipt!(warehouse)
    business.goods_receipts.build(warehouse: warehouse, received_on: Date.current, funding_source_kind: "supplier_credit",
                                  created_by: owner).tap do |receipt|
      receipt.items.build(product: product, quantity: 1, unit_cost: 5)
      receipt.save!
    end
  end

  # A role saved before the retirement: `active` saved normally, then the
  # retired keys written to the columns (no form can), each with `scope` and,
  # for Selected Warehouses, a row per warehouse — as old data still holds them.
  def stale_role!(name:, retired:, active: %w[view_employees], scope: "selected_warehouses", warehouses: [ main ], owning: business)
    inventory_role!(owning, name: name, permissions: active, warehouses: warehouses).tap do |role|
      role.update_columns(permissions: role.permissions + retired,
                          permission_scopes: scope ? role.permission_scopes.merge(retired.index_with { scope }) : role.permission_scopes)
      if scope == "selected_warehouses"
        PermissionRoleWarehouseScope.insert_all!(retired.product(warehouses).map do |perm, wh|
          { business_id: owning.id, permission_role_id: role.id, permission: perm, warehouse_id: wh.id,
            created_at: Time.current, updated_at: Time.current }
        end)
      end
    end
  end

  def holder_of(role) = create(:user, business: role.business).tap { _1.update_column(:permission_role_id, role.id) }

  describe "the catalogue" do
    it "retires both keys: in no group, never valid, never scopable, no dependency, no preset" do
      expect(PermissionRole::RETIRED_PERMISSIONS).to include(*keys)
      expect(PermissionRole::ALL_PERMISSIONS & keys).to be_empty
      expect(PermissionRole::PERMISSION_GROUPS.values.flatten & keys).to be_empty
      keys.each { expect(PermissionRole.warehouse_scopable?(_1)).to be(false) }
      expect(PermissionRole::PERMISSION_DEPENDENCIES.keys & keys).to be_empty
      expect(PermissionRole::PERMISSION_DEPENDENCIES.values.flatten & keys).to be_empty
      PermissionRole::DEFAULT_PERMISSIONS_BY_ROLE_TYPE.each_value { expect(_1 & keys).to be_empty }
      expect(PermissionRole::ALL_PERMISSIONS).to include("view_goods_receipts", "view_purchase_requests", "view_stock_adjustments",
                                                         "view_stock_valuation", "view_warehouses", "manage_warehouses")
      expect(PermissionRole::PERMISSION_DEPENDENCIES.values_at("create_goods_receipts", "create_purchase_requests",
                                                               "manage_stock_counts", "manage_stock_transfers"))
        .to eq([ %w[view_goods_receipts], %w[view_purchase_requests], %w[view_stock_count_reports], %w[view_stock_transfers] ])
      expect(PermissionRole::PERMISSION_DEPENDENCIES["manage_inventory"]).to be_nil
    end

    it "has no compatibility layer left — no pending list, replacement map, equivalence or carry-over" do
      expect(PermissionRole.const_defined?(:PENDING_RETIREMENT_PERMISSIONS)).to be(false)
      expect(PermissionRole.const_defined?(:LEGACY_PERMISSION_REPLACEMENTS)).to be(false)
      expect(PermissionRole.method_defined?(:legacy_equivalents)).to be(false)
      expect(defined?(OrganizationAccess::LegacyPermissionCarry)).to be_nil
      expect(Inventory::WarehousePermissions.constants.grep(/VIEW_INVENTORY|LEGACY/)).to be_empty
      lists = Inventory::WarehousePermissions.constants.map { Inventory::WarehousePermissions.const_get(_1) }.grep(Array).flatten
      expect(lists & keys).to be_empty
      expect(Inventory::StockTransferAuthorization::LEGACY_PERMISSIONS.values.flatten & keys).to be_empty
    end

    it "shows neither key on Role Edit or the role page, even for a role that still stores them" do
      role = stale_role!(name: "Legacy", retired: keys, active: %w[view_goods_receipts create_goods_receipts])
      sign_in owner
      [ edit_admin_permission_role_path(role), admin_permission_role_path(role) ].each do |path|
        get path
        expect(response).to have_http_status(:ok)
        expect(doc.at_css("#perm_view_inventory, #perm_manage_product_availability")).to be_nil
        expect(doc.at_css("[data-testid='legacy-inventory-permissions']")).to be_nil
        expect(response.body).not_to match(/View Inventory(?! Reports)/)
      end
    end
  end

  describe "the new View permissions — read-only, each in its own scope" do
    it "View Goods Receipts lists receipts of its scope only, and creates nothing" do
      mine, theirs = receipt!(main), receipt!(annex)
      sign_in user(:view_goods_receipts)
      get inventory_goods_receipts_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(mine.receipt_number)
      expect(response.body).not_to include(theirs.receipt_number)
      get new_inventory_goods_receipt_path
      refused!
    end

    it "View Purchase Requests, View Stock Adjustments and View Stock Count Reports open their lists, read-only" do
      { view_purchase_requests: [ inventory_purchase_requests_path, new_inventory_purchase_request_path ],
        view_stock_adjustments: [ inventory_stock_adjustments_path, new_inventory_stock_adjustment_path ],
        view_stock_count_reports: [ inventory_stock_counts_path, new_inventory_stock_count_path ] }.each do |perm, (list, form)|
        sign_in user(perm)
        get list
        expect(response).to have_http_status(:ok), perm.to_s
        get form
        refused!
        sign_out :user
      end
    end

    it "View Stock Valuation adds value, cost and history to the product pages; View Products alone never does" do
      sign_in user(:view_products)
      get inventory_product_path(product)
      expect(doc.at_css("[data-testid='product-show-stats']")).to be_nil
      get inventory_products_path
      expect(doc.at_css("[data-testid='summary-stock-value']")).to be_nil
      sign_out :user

      sign_in user(:view_products, :view_stock_valuation)
      get inventory_product_path(product)
      expect(doc.at_css("[data-testid='product-show-stats']")).to be_present
      get inventory_products_path
      expect(doc.at_css("[data-testid='summary-stock-value']")).to be_present
    end

    it "opens no other inventory screen" do
      sign_in user(:view_goods_receipts)
      [ inventory_products_path, inventory_suppliers_path, inventory_warehouses_path, inventory_purchase_requests_path,
        inventory_stock_adjustments_path ].each do |path|
        get path
        expect(response).to redirect_to(root_path), path
      end
    end
  end

  describe "a role still storing the retired keys (before the cleanup)" do
    let(:role)   { stale_role!(name: "Storekeepers", retired: keys) }
    let(:holder) { holder_of(role) }

    it "is honoured by nothing: no permission check, no warehouse reach" do
      fresh = User.find(holder.id)
      keys.each do |key|
        expect(fresh.can?(key)).to be(false)
        expect(fresh.permission_role.has_permission?(key)).to be(false)
        expect(Array(fresh.inventory_warehouse_ids(key))).to be_empty
      end
    end

    it "opens no inventory screen" do
      receipt!(main)
      sign_in holder
      [ inventory_products_path, inventory_suppliers_path, inventory_warehouses_path, inventory_purchase_requests_path,
        inventory_goods_receipts_path, inventory_stock_adjustments_path, inventory_stock_counts_path, inventory_stock_transfers_path,
        inventory_availability_reconciliation_path, inventory_product_path(product) ].each do |path|
        get path
        expect(response).to redirect_to(root_path), path
      end
    end

    it "cannot manage product availability through manage_product_availability" do
      sign_in holder
      expect do
        post inventory_warehouse_product_availabilities_path(main), params: { items: { product.id => { selected: "1" } } }
      end.not_to change(ProductWarehouseSetting, :count)
    end
  end

  describe "warehouses" do
    it "are opened by View Warehouses, in its own scope" do
      sign_in user(:view_warehouses)
      get inventory_warehouses_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Main Store")
      expect(response.body).not_to include("Annex Store", "Foreign Store")
    end
  end

  describe "product availability" do
    def add!(warehouse) = post inventory_warehouse_product_availabilities_path(warehouse), params: { items: { product.id => { selected: "1" } } }

    it "is managed by Manage Warehouses inside its own scope" do
      sign_in user(:view_warehouses, :manage_warehouses)
      expect { add!(main) }.to change(ProductWarehouseSetting, :count).by(1)
      expect { add!(annex) }.not_to change(ProductWarehouseSetting, :count)
      expect { add!(other_house) }.not_to change(ProductWarehouseSetting, :count)
    end

    it "is never managed through Manage Inventory or View Warehouses" do
      sign_in user(:manage_inventory, :view_warehouses)
      expect { add!(main) }.not_to change(ProductWarehouseSetting, :count)
    end
  end

  describe "saving a role" do
    it "drops a stored retired key, its scope value and its Selected Warehouses rows on any save (Role Edit)" do
      role = stale_role!(name: "Storekeepers", retired: keys, active: %w[view_goods_receipts create_goods_receipts])
      sign_in owner
      patch admin_permission_role_path(role), params: { permission_role: {
        name: role.name, permissions: [ "", "view_goods_receipts", "create_goods_receipts" ],
        permission_scopes: { "view_goods_receipts" => "selected_warehouses", "create_goods_receipts" => "selected_warehouses" },
        warehouse_scopes: { "view_goods_receipts" => [ "", main.id.to_s ], "create_goods_receipts" => [ "", main.id.to_s ] }
      } }
      expect(response).to redirect_to(admin_permission_role_path(role))
      role.reload
      expect(role.permissions).to contain_exactly("view_goods_receipts", "create_goods_receipts")
      expect(role.permission_scopes.keys & keys).to be_empty
      expect(rows(role).map(&:first) & keys).to be_empty
      expect(rows(role)).to contain_exactly([ "create_goods_receipts", main.id ], [ "view_goods_receipts", main.id ])
    end

    it "never grants either key, from a form or the console" do
      plain = inventory_role!(business, name: "Plain", permissions: %w[view_products], warehouses: [ main ])
      sign_in owner
      patch admin_permission_role_path(plain), params: { permission_role: {
        name: plain.name, permissions: [ "", "view_products", *keys ],
        permission_scopes: { "view_products" => "selected_warehouses", "view_inventory" => "branch_warehouse" },
        warehouse_scopes: { "view_products" => [ "", main.id.to_s ] }
      } }
      expect(plain.reload.permissions).to eq(%w[view_products])
      expect(plain.permission_scopes.keys & keys).to be_empty
      console = business.permission_roles.create!(name: "Console", permissions: %w[view_employees] + keys,
                                                  permission_scopes: { "view_inventory" => "business" })
      expect(console.reload.permissions).to eq(%w[view_employees])
      expect(console.permission_scopes.keys & keys).to be_empty
    end
  end

  describe "the data step (test database only)" do
    let(:migration) { OrganizationAccess::LegacyInventoryPermissionMigration }
    let(:cleanup)   { OrganizationAccess::RetiredPermissionCleanup }

    def snapshot = PermissionRole.order(:id).map { |r| [ r.id, r.attributes.except("updated_at"), rows(r) ] }

    it "reports losses, the proposed grants (the retired key's own scope copied), gaps and blockers — read-only" do
      role = stale_role!(name: "Storekeepers", retired: %w[view_inventory], active: %w[view_products])
      unscoped = stale_role!(name: "Unscoped", retired: %w[view_inventory], scope: nil)
      before = snapshot
      report = migration.report(business_ids: [ business.id ])
      expect(snapshot).to eq(before)

      entry = report.find { _1.role_id == role.id }
      expect(entry.loses).to include("Products and stock levels", "Entry to the Inventory module")
      added = entry.mappings.select { _1.action == :add }.to_h { [ _1.permission, [ _1.scope, _1.warehouse_ids ] ] }
      expect(added.keys).to match_array(migration::VIEW_REPLACEMENTS - %w[view_products])
      scoped, business_wide = added.partition { |perm, _| PermissionRole.warehouse_scopable?(perm) }
      expect(scoped.map(&:last).uniq).to eq([ [ "selected_warehouses", [ main.id ] ] ])
      expect(business_wide.to_h).to eq("view_suppliers" => [ nil, [] ])
      expect(entry.mappings.find { _1.permission == "view_products" }.action).to eq(:keep)
      expect(entry.narrowing.join).to include("Warehouses pages")
      expect(entry).not_to be_blocked

      blocked = report.find { _1.role_id == unscoped.id }
      expect(blocked.blockers.join).to include("no warehouse scope")
      expect(blocked.mappings).to be_empty # no scope is invented
    end

    it "lists the operations a role keeps without their View once nothing is granted" do
      role = inventory_role!(business, name: "Receivers", permissions: %w[view_goods_receipts create_goods_receipts], warehouses: [ main ])
      role.update_columns(permissions: %w[view_inventory create_goods_receipts],
                          permission_scopes: role.permission_scopes.except("view_goods_receipts").merge("view_inventory" => "branch_warehouse"))
      entry = migration.report(business_ids: [ business.id ]).find { _1.role_id == role.id }
      expect(entry.gaps_without_grant).to eq([ "create_goods_receipts → view_goods_receipts" ])
    end

    it "grants the replacements to named, unblocked roles only — audited; the retired keys go with that save" do
      role = stale_role!(name: "Storekeepers", retired: %w[view_inventory], active: %w[view_products])
      unscoped = stale_role!(name: "Unscoped", retired: %w[view_inventory], scope: nil)
      availability = stale_role!(name: "Availability", retired: keys)
      untouched = stale_role!(name: "Not named", retired: %w[view_inventory])

      result = migration.grant!(role_ids: [ role.id, unscoped.id, availability.id ])
      expect(result.applied.map(&:role_id)).to eq([ role.id ])
      expect(result.skipped.map(&:role_id)).to contain_exactly(unscoped.id, availability.id)

      role.reload
      expect(role.permissions).to match_array(migration::VIEW_REPLACEMENTS)
      expect(role.permission_scopes.keys & keys).to be_empty
      expect(rows(role).map(&:first) & keys).to be_empty
      selections = OrganizationAccess::RoleWarehouseScopes.selections_for(role: role)
      expect(selections.slice("view_goods_receipts", "view_stock_valuation").values.uniq).to eq([ [ main.id ] ])
      audit = AuditLog.find_by!(auditable: role, action: migration::AUDIT_ACTION)
      expect(audit.actor).to eq(owner)
      expect(audit.metadata["removed_retired_rows"]).to eq([ [ "view_inventory", main.id ] ])
      [ unscoped, availability, untouched ].each { expect(_1.reload.permissions).to include("view_inventory") }

      sign_in holder_of(role)
      get inventory_goods_receipts_path
      expect(response).to have_http_status(:ok)
      get inventory_warehouses_path
      refused! # no Warehouses replacement for View Inventory (owner decision)
    end

    it "turns Manage Product Availability into Manage Warehouses only on an explicit decision, flagged as broadening" do
      role = stale_role!(name: "Availability", retired: %w[manage_product_availability], active: %w[view_products])
      expect(migration.report(business_ids: [ business.id ]).find { _1.role_id == role.id }).to be_blocked
      decided = migration.report(business_ids: [ business.id ], availability_decisions: [ role.id ]).find { _1.role_id == role.id }
      expect(decided).not_to be_blocked
      expect(decided.broadening.join).to include("Manage Warehouses")

      migration.grant!(role_ids: [ role.id ], availability_role_ids: [ role.id ])
      expect(role.reload.permissions).to include("view_warehouses", "manage_warehouses")
      expect(role.permissions & keys).to be_empty
      expect(OrganizationAccess::RoleWarehouseScopes.selections_for(role: role)["manage_warehouses"]).to eq([ main.id ])
    end

    it "the retired-permission cleanup removes both keys completely from every role, any business — audited, idempotent" do
      mine = stale_role!(name: "Mine", retired: keys, active: %w[view_goods_receipts])
      branch_scoped = stale_role!(name: "Branch", retired: %w[view_inventory], scope: "branch_warehouse")
      unscoped = stale_role!(name: "Unscoped", retired: %w[view_inventory], scope: nil)
      create(:user, :owner, business: other)
      foreign = stale_role!(name: "Foreign", retired: keys, warehouses: [ other_house ], owning: other)
      clean = inventory_role!(business, name: "Clean", permissions: %w[view_goods_receipts], warehouses: [ annex ])
      clean_before = clean.reload.attributes.except("updated_at")

      expect(cleanup.report.map(&:role_id)).to include(mine.id, branch_scoped.id, unscoped.id, foreign.id)
      expect(cleanup.report.map(&:role_id)).not_to include(clean.id)
      expect(cleanup.call!).to be_ok

      [ mine, branch_scoped, unscoped, foreign ].each do |r|
        r.reload
        expect(r.permissions & keys).to be_empty
        expect(r.permission_scopes.keys & keys).to be_empty
        expect(rows(r).map(&:first) & keys).to be_empty
        expect(AuditLog.where(auditable: r, action: cleanup::AUDIT_ACTION)).to exist
      end
      expect(mine.permissions).to eq(%w[view_goods_receipts])
      expect(rows(mine)).to eq([ [ "view_goods_receipts", main.id ] ])
      expect(clean.reload.attributes.except("updated_at")).to eq(clean_before)
      expect(migration.report).to be_empty
      expect(cleanup.report).to be_empty
    end
  end
end
