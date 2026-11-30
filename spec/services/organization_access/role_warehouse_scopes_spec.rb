require "rails_helper"

# OrganizationAccess::RoleWarehouseScopes — the contract Role Edit uses for the
# Selected Warehouses lists of inventory warehouse scopes (2026-11-26).
# Registration and delegation, following OrganizationAccess::UserWarehouseAccess.
#
# Regression: Role Edit raised NotRegistered on a development server that had
# been booted before config/initializers/organization_access_role_warehouse_scopes.rb
# existed (initializers run only at boot). These examples pin that the handler
# is registered at boot, re-registered by every code reload (to_prepare), and
# wired only through that composition root.
RSpec.describe OrganizationAccess::RoleWarehouseScopes do
  composition_root = "config/initializers/organization_access_role_warehouse_scopes.rb"

  around do |example|
    registered = described_class.instance_variable_get(:@handler)
    example.run
  ensure
    described_class.instance_variable_set(:@handler, registered)
  end

  it "is registered with the Inventory implementation at boot" do
    expect(described_class.handler).to equal(Inventory::RoleWarehouseScopes)
  end

  it "is registered again by a code reload (the to_prepare hook of the composition root)" do
    described_class.instance_variable_set(:@handler, nil)
    expect { described_class.handler }.to raise_error(described_class::NotRegistered)

    Rails.application.reloader.prepare!

    expect(described_class.handler).to equal(Inventory::RoleWarehouseScopes)
  end

  it "is wired in its composition root; Organization & Access code never names the implementation" do
    expect(File.read(Rails.root.join(composition_root)))
      .to match(/to_prepare.*OrganizationAccess::RoleWarehouseScopes\.register\(Inventory::RoleWarehouseScopes\)/m)

    organization_access = Dir.glob(Rails.root.join("app/{services,models}/organization_access/**/*.rb")) +
                          Dir.glob(Rails.root.join("app/{controllers,views}/admin/permission_roles*{,/**/*}.{rb,erb}"))
    callers = organization_access.select { |f| File.read(f).match?(/\bInventory::RoleWarehouseScopes\b/) }
    expect(callers).to be_empty
  end

  it "delegates every operation to the registered handler" do
    role  = build_stubbed(:permission_role)
    actor = build_stubbed(:user)
    fake = Module.new do
      def self.selections_for(role:) = { "view_products" => [ role.id ] }
      def self.options_for(actor:) = [ { id: actor.id } ]
      def self.replace!(role:, selections:, actor:) = [ role.id, selections, actor.id ]
      def self.overbroad_for(actor:, role:) = { "view_products" => [ actor.id, role.id ] }
      def self.retired_rows_for(role:) = [ [ "retired", role.id ] ]
      def self.remove_retired_rows!(role:) = [ [ "removed", role.id ] ]
    end
    described_class.register(fake)

    expect(described_class.selections_for(role: role)).to eq("view_products" => [ role.id ])
    expect(described_class.options_for(actor: actor)).to eq([ { id: actor.id } ])
    expect(described_class.replace!(role: role, selections: { "a" => [ 1 ] }, actor: actor)).to eq([ role.id, { "a" => [ 1 ] }, actor.id ])
    expect(described_class.overbroad_for(actor: actor, role: role)).to eq("view_products" => [ actor.id, role.id ])
    expect(described_class.retired_rows_for(role: role)).to eq([ [ "retired", role.id ] ])
    expect(described_class.remove_retired_rows!(role: role)).to eq([ [ "removed", role.id ] ])
  end

  it "refuses a handler that does not implement the contract" do
    expect { described_class.register(Module.new { def self.selections_for(role:) = {} }) }
      .to raise_error(ArgumentError, /options_for, replace!/)
  end

  it "raises — never answers with a fake handler — when none is registered" do
    described_class.instance_variable_set(:@handler, nil)

    expect { described_class.options_for(actor: build_stubbed(:user)) }.to raise_error(described_class::NotRegistered)
  end

  # I1 (2026-11-28): what a non-owner may not hand out, per permission.
  describe ".overbroad_for" do
    let(:business) { create(:business) }
    let!(:owner)   { create(:user, :owner, business: business) }
    let!(:a)       { business.warehouses.create!(name: "A") }
    let!(:b)       { business.warehouses.create!(name: "B") }
    # view_inventory reaches A + B; approve_goods_receipts reaches A only.
    let(:editor) do
      role = inventory_role!(business, permissions: %w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation approve_goods_receipts])
      select_warehouses!(role, [ a ], permissions: %w[approve_goods_receipts])
      create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
    end

    def role_with(permissions, scopes = {}, rows = {})
      inventory_role!(business, permissions: permissions, permission_scopes: scopes).tap do |role|
        rows.each { |permission, warehouses| select_warehouses!(role, warehouses, permissions: [ permission ]) }
      end
    end

    it "flags Branch Warehouse as owner-only and a stored warehouse outside the actor's reach, each permission on its own" do
      role = role_with(%w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation approve_goods_receipts], { "view_products" => "branch_warehouse" },
                       "approve_goods_receipts" => [ a, b ])
      expect(described_class.overbroad_for(actor: editor, role: role))
        .to eq("view_products" => :branch_warehouse_owner_only, "approve_goods_receipts" => :outside_reach)
    end

    it "accepts a stored list inside the actor's reach for that same permission" do
      role = role_with(%w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation approve_goods_receipts], {}, "view_products" => [ a, b ], "approve_goods_receipts" => [ a ])
      expect(described_class.overbroad_for(actor: editor, role: role)).to eq({})
    end

    it "treats a permission the actor does not hold as reaching nothing" do
      role = role_with(%w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation confirm_goods_receipts], {}, "view_products" => [ a ], "confirm_goods_receipts" => [ a ])
      expect(described_class.overbroad_for(actor: editor, role: role)).to eq("confirm_goods_receipts" => :outside_reach)
    end

    it "reads the in-memory scope value (an unsaved Branch Warehouse switch is flagged)" do
      role = role_with(%w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation], {}, "view_products" => [ a ])
      role.permission_scopes = { "view_products" => "branch_warehouse" }
      expect(described_class.overbroad_for(actor: editor, role: role)).to eq("view_products" => :branch_warehouse_owner_only)
    end

    it "never flags anything for the owner, nor a role without inventory scopes" do
      role = role_with(%w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation], { "view_products" => "branch_warehouse" })
      expect(described_class.overbroad_for(actor: owner, role: role)).to eq({})
      expect(described_class.overbroad_for(actor: editor, role: business.permission_roles.create!(name: "HR", permissions: %w[view_employees])))
        .to eq({})
    end
  end
end
