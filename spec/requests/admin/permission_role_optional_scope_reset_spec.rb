require "rails_helper"

# Regression (2026-12-01): an OPTIONAL warehouse scope (Manage Products — it
# limits only "Exclude this product from this warehouse") can be reset to
# None after one was configured. Role Edit submits an empty scope value and an
# empty warehouse list; the save keeps the permission, clears the scope,
# deletes the stale Selected Warehouses rows (audited), and the holders can
# exclude nowhere. A MANDATORY scope still cannot be emptied.
RSpec.describe "Role Edit — reset an optional warehouse scope to None", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Depot", kind: "central") }
  let!(:east)    { business.warehouses.create!(name: "East Depot", kind: "central") }

  let!(:role) do
    inventory_role!(business, name: "Catalogue", permissions: %w[view_products manage_products],
                              permission_scopes: { "manage_products" => "selected_warehouses" }, warehouses: [ main, east ])
      .tap { select_warehouses!(_1, [ main, east ], permissions: %w[manage_products]) }
  end
  let!(:holder) { create(:user, business: business).tap { _1.update_column(:permission_role_id, role.id) } }

  def rows(permission = "manage_products")
    PermissionRoleWarehouseScope.where(permission_role_id: role.id, permission: permission).order(:warehouse_id).pluck(:warehouse_id)
  end

  # Exactly what Role Edit submits: every scope select and every row's list
  # (with its blank sentinel). view_products keeps its Selected Warehouses.
  def save(manage_products_scope:, manage_products_ids: [])
    patch admin_permission_role_path(role), params: { permission_role: {
      name: role.name, permissions: %w[view_products manage_products],
      permission_scopes: { "view_products" => "selected_warehouses", "manage_products" => manage_products_scope },
      warehouse_scopes: { "view_products" => [ "", main.id.to_s, east.id.to_s ],
                          "manage_products" => [ "" ] + manage_products_ids.map(&:to_s) }
    } }
  end

  def exclude_reach = User.find(holder.id).inventory_warehouse_ids(*Inventory::WarehousePermissions::PRODUCT_EXCLUSION)

  it "starts with a configured scope" do
    expect(role.warehouse_scope_for("manage_products")).to eq("selected_warehouses")
    expect(rows).to eq([ main.id, east.id ])
    expect(exclude_reach).to eq([ main.id, east.id ].sort)
  end

  it "resets Selected warehouses to None: permission kept, scope and rows cleared, audited, persisted" do
    sign_in owner
    save(manage_products_scope: "")
    expect(response).to redirect_to(admin_permission_role_path(role))

    role.reload
    expect(role.permissions).to include("manage_products")
    expect(role.permission_scopes).not_to have_key("manage_products")
    expect(role.warehouse_scope_for("manage_products")).to be_nil
    expect(rows).to be_empty
    expect(rows("view_products")).to eq([ main.id, east.id ]) # untouched
    expect(exclude_reach).to eq([])
    audit = AuditLog.where(auditable: role, action: "warehouse_scopes_update").order(:id).last
    expect(audit.changes_json["manage_products"]).to eq([ [ main.id, east.id ].sort, [] ])

    # Re-opened: rendered as None (no scope chosen, no warehouse carried).
    get edit_admin_permission_role_path(role)
    doc = Nokogiri::HTML(response.body)
    expect(doc.at_css("select[name='permission_role[permission_scopes][manage_products]'] option[selected]")).to be_nil
    expect(doc.css("[data-testid='warehouse-scope-manage_products'] input[data-scope-id]")).to be_empty
    expect(doc.at_css("[data-testid='scope-chip-manage_products']")["data-state"]).to eq("unscoped")
    expect(doc.at_css("[data-testid='scope-picker-kind-none']")).to be_present

    # Saving the re-opened form unchanged keeps None.
    save(manage_products_scope: "")
    expect(response).to redirect_to(admin_permission_role_path(role))
    expect(role.reload.warehouse_scope_for("manage_products")).to be_nil
    expect(rows).to be_empty
  end

  it "resets Branch warehouse to None, and a scope can be set again afterwards" do
    role.update!(permission_scopes: role.permission_scopes.merge("manage_products" => "branch_warehouse"))
    PermissionRoleWarehouseScope.where(permission_role_id: role.id, permission: "manage_products").delete_all
    sign_in owner

    save(manage_products_scope: "")
    expect(role.reload.warehouse_scope_for("manage_products")).to be_nil

    save(manage_products_scope: "selected_warehouses", manage_products_ids: [ east.id ])
    expect(response).to redirect_to(admin_permission_role_path(role))
    expect(role.reload.warehouse_scope_for("manage_products")).to eq("selected_warehouses")
    expect(rows).to eq([ east.id ])
  end

  it "lets a non-owner role editor reset it to None (narrowing never widens access)" do
    admin_role = inventory_role!(business, name: "Admins", permissions: %w[manage_roles view_products manage_products],
                                           permission_scopes: { "manage_products" => "selected_warehouses" }, warehouses: [ main, east ])
    select_warehouses!(admin_role, [ main, east ], permissions: %w[manage_products])
    sign_in create(:user, business: business).tap { _1.update_column(:permission_role_id, admin_role.id) }

    save(manage_products_scope: "")
    expect(response).to redirect_to(admin_permission_role_path(role))
    expect(role.reload.warehouse_scope_for("manage_products")).to be_nil
    expect(rows).to be_empty
  end

  it "still refuses emptying a MANDATORY scope (View Products)" do
    sign_in owner
    patch admin_permission_role_path(role), params: { permission_role: {
      name: role.name, permissions: %w[view_products manage_products],
      permission_scopes: { "view_products" => "", "manage_products" => "selected_warehouses" },
      warehouse_scopes: { "view_products" => [ "" ], "manage_products" => [ "", main.id.to_s, east.id.to_s ] }
    } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(role.reload.warehouse_scope_for("view_products")).to eq("selected_warehouses")
    expect(rows).to eq([ main.id, east.id ])
  end
end
