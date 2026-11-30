require "rails_helper"

# Inventory warehouse access — the ONE rule (approved 2026-11-27): the
# explicit warehouse scope of each inventory permission on the user's role.
#   1. the user must hold the permission;
#   2. the permission must have an explicit scope (a role cannot be saved
#      without one); Branch Warehouse or Selected Warehouses, nothing else;
#   3. each permission resolves on its own — never shared, inherited, merged
#      with or widened by another permission;
#   4. owners reach every operational warehouse of their own business — the
#      only unrestricted case; everything else fails closed.
RSpec.describe "Inventory warehouse scopes (the only source of warehouse access)" do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }

  let!(:central)   { business.warehouses.create!(name: "Central", kind: "central") }
  let!(:shubra)    { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)      { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:shubra_wh) { business.warehouses.create!(name: "Shubra WH", kind: "branch", branch: shubra) }
  let!(:nasr_wh)   { business.warehouses.create!(name: "Nasr WH", kind: "branch", branch: nasr) }
  let!(:foreign)   { other.warehouses.create!(name: "Foreign") }

  def role_with(scopes, extra_permissions: [])
    business.permission_roles.create!(name: "Role #{SecureRandom.hex(3)}",
                                      permissions: (scopes.keys.map(&:to_s) + extra_permissions.map(&:to_s)).uniq,
                                      permission_scopes: scopes.transform_keys(&:to_s))
  end

  def holder(role) = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }

  def select!(role, permission, *warehouses)
    warehouses.each do |w|
      PermissionRoleWarehouseScope.create!(business: business, permission_role_id: role.id, permission: permission.to_s, warehouse: w)
    end
  end

  def shift!(user, branch, **attrs) = create(:shift_assignment, user: user, branch: branch, **attrs)
  def ids(user, *permissions) = User.find(user.id).inventory_warehouse_ids(*permissions)

  describe "the role: an explicit scope is mandatory" do
    it "offers exactly Branch Warehouse and Selected Warehouses" do
      expect(PermissionRole::WAREHOUSE_SCOPE_OPTIONS).to eq(%w[branch_warehouse selected_warehouses])
      expect(PermissionRole.scope_options_for("approve_goods_receipts")).to eq(%w[branch_warehouse selected_warehouses])
    end

    it "refuses a warehouse-scopable permission without a scope" do
      role = business.permission_roles.new(name: "No scope", permissions: %w[view_products approve_goods_receipts],
                                           permission_scopes: { "view_products" => "branch_warehouse" })
      expect(role).not_to be_valid
      expect(role.errors[:permission_scopes].join).to include(I18n.t("admin.permission_roles.permissions.approve_goods_receipts"))
    end

    it "refuses a blank, a removed or a data-scope value" do
      [ "", "default", "all_warehouses", "business", "branch" ].each do |bad|
        role = business.permission_roles.new(name: "Bad #{bad}", permissions: %w[view_goods_receipts],
                                             permission_scopes: { "view_goods_receipts" => bad })
        expect(role).not_to be_valid, bad.inspect
      end
    end

    it "drops the scope of an unchecked permission" do
      role = role_with({ view_goods_receipts: "branch_warehouse", approve_goods_receipts: "branch_warehouse" })
      role.update!(permissions: %w[view_goods_receipts])
      expect(role.reload.permission_scopes).to eq("view_goods_receipts" => "branch_warehouse")
    end

    it "no longer knows access_all_warehouses or manage_warehouse_access" do
      expect(PermissionRole::ALL_PERMISSIONS).not_to include("access_all_warehouses", "manage_warehouse_access")
      old = business.permission_roles.new(name: "Old", permissions: %w[access_all_warehouses view_employees])
      old.validate
      expect(old.permissions).to eq(%w[view_employees]) # retired: dropped on save, never kept
    end

    it "leaves catalogue permissions without a scope" do
      role = business.permission_roles.create!(name: "Catalogue", permissions: %w[view_products view_suppliers manage_suppliers],
                                               permission_scopes: { "view_products" => "branch_warehouse" })
      expect(role).to be_valid
    end
  end

  describe "Branch Warehouse" do
    let(:role) { role_with({ view_products: "branch_warehouse" }) }

    it "resolves today's shift branch to its branch warehouse" do
      user = holder(role)
      shift!(user, shubra)
      expect(ids(user, :view_products)).to eq([ shubra_wh.id ])
    end

    it "denies without a shift, with an ended shift, an inactive or non-sales branch, or no branch warehouse" do
      user = holder(role)
      nasr.update_column(:branch_manager_id, user.id) # managing a branch grants nothing
      expect(ids(user, :view_products)).to eq([])

      shift!(user, shubra, effective_from: 2.months.ago.to_date, effective_to: 1.month.ago.to_date)
      expect(ids(user, :view_products)).to eq([])

      ShiftAssignment.where(user: user).delete_all
      shift!(user, create(:branch, business: business, name: "Bare", branch_type: "sales"))
      expect(ids(user, :view_products)).to eq([])

      ShiftAssignment.where(user: user).delete_all
      shift!(user, shubra)
      shubra.update_column(:active, false)
      expect(ids(user, :view_products)).to eq([])
      shubra.update_columns(active: true, branch_type: "laundry")
      expect(ids(user, :view_products)).to eq([])
    end
  end

  describe "Selected Warehouses" do
    it "resolves exactly that permission's list, ignoring another business's and the other permissions' rows" do
      role = role_with({ view_goods_receipts: "selected_warehouses", approve_goods_receipts: "selected_warehouses" })
      select!(role, :view_goods_receipts, shubra_wh, nasr_wh)
      select!(role, :approve_goods_receipts, central)
      user = holder(role)

      expect(ids(user, :view_goods_receipts)).to eq([ shubra_wh.id, nasr_wh.id ].sort)
      expect(ids(user, :approve_goods_receipts)).to eq([ central.id ])
    end

    it "is empty when nothing is selected" do
      expect(ids(holder(role_with({ view_products: "selected_warehouses" })), :view_products)).to eq([])
    end

    it "never includes a warehouse created later until it is selected" do
      role = role_with({ view_products: "selected_warehouses" })
      select!(role, :view_products, central)
      user = holder(role)
      new_wh = business.warehouses.create!(name: "Brand new", kind: "central")

      expect(ids(user, :view_products)).to eq([ central.id ])
      select!(role, :view_products, new_wh)
      expect(ids(user, :view_products)).to eq([ central.id, new_wh.id ].sort)
    end
  end

  describe "permission isolation" do
    it "never lends a scope to another permission" do
      role = role_with({ view_products: "selected_warehouses", create_stock_issues: "selected_warehouses",
                         view_stock_issues: "selected_warehouses" })
      select!(role, :view_products, shubra_wh, nasr_wh, central)
      select!(role, :view_stock_issues, nasr_wh)
      user = holder(role)

      expect(ids(user, :create_stock_issues)).to eq([]) # its own list is empty
      expect(ids(user, :view_stock_issues)).to eq([ nasr_wh.id ])
      expect(ids(user, :approve_stock_issues)).to eq([]) # not held
      expect(ids(user, :view_inventory_reports)).to eq([]) # not held, never View Inventory's
    end

    it "unions only the alternatives of one check (an operation and its umbrella), each by its own scope" do
      role = role_with({ approve_goods_receipts: "selected_warehouses", manage_inventory: "selected_warehouses",
                         view_goods_receipts: "branch_warehouse" })
      select!(role, :approve_goods_receipts, shubra_wh)
      select!(role, :manage_inventory, central)
      user = holder(role)

      expect(ids(user, *Inventory::WarehousePermissions::RECEIPTS[:approve])).to eq([ shubra_wh.id, central.id ].sort)
    end
  end

  describe "no fallback" do
    it "gives nothing to a user without a role, and ignores managed branches" do
      user = create(:user, business: business)
      shubra.update_column(:branch_manager_id, user.id)
      expect(ids(user, :view_products)).to eq([])
    end

    it "gives nothing for a stored scope the role no longer validates (forced past validation)" do
      role = role_with({ view_products: "branch_warehouse" })
      role.update_column(:permission_scopes, { "view_products" => "all_warehouses" })
      user = holder(role)
      shift!(user, shubra)

      expect(ids(user, :view_products)).to eq([])
    end

    it "raises — never answers — for a call naming no permission" do
      expect { holder(role_with({ view_products: "branch_warehouse" })).inventory_warehouse_ids }.to raise_error(ArgumentError)
    end

    it "refuses a provider answer that is not an Array" do
      user = holder(role_with({ view_products: "branch_warehouse" }))
      allow(OrganizationAccess::WarehouseAccessProvider).to receive(:scoped_warehouse_ids_for).and_return(nil)
      expect { ids(user, :view_products) }.to raise_error(ArgumentError, /branch_warehouse/)
    end
  end

  describe "owners" do
    it "reach every operational warehouse of their own business, whatever is asked" do
      owner = create(:user, :owner, business: business)
      expect(owner.inventory_warehouse_ids(:approve_goods_receipts)).to be_nil
      expect(Inventory::WarehouseReach.permits?(owner, foreign, permissions: %w[view_products])).to be(false)
    end
  end
end
