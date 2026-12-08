require "rails_helper"

# Inventory role permission audit (owner decision 2026-11-28): every change
# to a role's inventory permissions is recorded in the actor's name, in the
# role save's transaction, fail-closed —
#   * "inventory_permissions_update": permissions granted / revoked
#     (changes["permissions"] = [before, after]) and each warehouse scope type
#     change (changes["scopes"][permission] = [before, after]);
#   * "warehouse_scopes_update" (RoleWarehouseScopes): warehouses added to /
#     removed from a Selected Warehouses list.
# A refused or failed change leaves no entry and saves nothing.
RSpec.describe "Inventory role permission audit", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main") }
  let!(:annex)   { business.warehouses.create!(name: "Annex") }
  let!(:role) do
    inventory_role!(business, name: "Clerks", permissions: %w[view_goods_receipts create_goods_receipts view_employees], warehouses: [ main ])
  end

  def entries(action = "inventory_permissions_update") = AuditLog.where(auditable: role, action: action).order(:id)

  def save(permissions:, scopes:, warehouses: {}, name: role.name)
    patch admin_permission_role_path(role), params: { permission_role: {
      name: name, permissions: permissions, permission_scopes: scopes,
      warehouse_scopes: warehouses.transform_values { |ids| [ "" ] + ids.map(&:to_s) }
    } }
  end

  before { sign_in owner }

  it "records a grant with its scope, and the warehouses of a new Selected list, in the actor's name" do
    expect do
      save(permissions: role.permissions + %w[approve_goods_receipts],
           scopes: role.permission_scopes.merge("approve_goods_receipts" => "selected_warehouses"),
           warehouses: { "view_goods_receipts" => [ main.id ], "create_goods_receipts" => [ main.id ], "approve_goods_receipts" => [ annex.id ] })
    end.to change { entries.count }.by(1)

    entry = entries.last
    expect(entry.actor).to eq(owner)
    expect(entry.metadata).to include("granted" => %w[approve_goods_receipts], "revoked" => [], "created" => false, "role_name" => "Clerks")
    expect(entry.changes_json["permissions"]).to eq([ %w[create_goods_receipts view_goods_receipts], %w[approve_goods_receipts create_goods_receipts view_goods_receipts] ])
    expect(entry.changes_json["scopes"]).to eq("approve_goods_receipts" => [ nil, "selected_warehouses" ])
    expect(entry.created_at).to be_within(1.minute).of(Time.current)
    expect(entries("warehouse_scopes_update").last.changes_json).to eq("approve_goods_receipts" => [ [], [ annex.id ] ])
  end

  it "records a revocation (with the scope it had) and a scope type change" do
    save(permissions: %w[view_goods_receipts view_employees], scopes: { "view_goods_receipts" => "branch_warehouse" })

    entry = entries.last
    expect(entry.metadata).to include("granted" => [], "revoked" => %w[create_goods_receipts])
    expect(entry.changes_json["scopes"]).to eq("view_goods_receipts" => [ "selected_warehouses", "branch_warehouse" ],
                                               "create_goods_receipts" => [ "selected_warehouses", nil ])
    expect(entries("warehouse_scopes_update").last.changes_json)
      .to eq("view_goods_receipts" => [ [ main.id ], [] ], "create_goods_receipts" => [ [ main.id ], [] ])
  end

  it "records the creation of a role with inventory permissions" do
    post admin_permission_roles_path, params: { permission_role: {
      name: "Receivers", permissions: %w[view_goods_receipts], permission_scopes: { "view_goods_receipts" => "branch_warehouse" }
    } }
    created = PermissionRole.find_by!(name: "Receivers")
    entry = AuditLog.find_by!(auditable: created, action: "inventory_permissions_update")
    expect(entry.metadata).to include("created" => true, "granted" => %w[view_goods_receipts])
    expect(entry.changes_json["scopes"]).to eq("view_goods_receipts" => [ nil, "branch_warehouse" ])
  end

  it "records nothing for a save that changes no inventory permission or scope" do
    expect do
      save(name: "Clerks (renamed)", permissions: role.permissions - %w[view_employees], scopes: role.permission_scopes,
           warehouses: { "view_goods_receipts" => [ main.id ], "create_goods_receipts" => [ main.id ] })
    end.not_to(change { AuditLog.where(auditable: role, action: %w[inventory_permissions_update warehouse_scopes_update]).count })
    expect(role.reload.name).to eq("Clerks (renamed)")
  end

  it "records nothing — and saves nothing — for a refused change" do
    narrow = inventory_role!(business, name: "Admins", permissions: %w[manage_roles view_goods_receipts create_goods_receipts view_employees],
                                       warehouses: [ main ])
    admin = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, narrow.id) }
    sign_in admin

    expect do
      save(permissions: role.permissions, scopes: role.permission_scopes,
           warehouses: { "view_goods_receipts" => [ main.id, annex.id ], "create_goods_receipts" => [ main.id ] }) # Annex: outside reach
      save(permissions: role.permissions, scopes: role.permission_scopes.merge("view_goods_receipts" => "branch_warehouse"),
           warehouses: { "create_goods_receipts" => [ main.id ] }) # Branch Warehouse: owner-only
    end.not_to(change { AuditLog.where(auditable: role).count })
    expect(response).to have_http_status(:unprocessable_content)
    expect(role.reload.warehouse_scopes).to eq("view_goods_receipts" => "selected_warehouses", "create_goods_receipts" => "selected_warehouses")
  end

  it "rolls the whole change back when the audit entry cannot be written (fail-closed)" do
    allow(AuditLog).to receive(:create!).and_wrap_original do |original, *args, **kwargs|
      raise ActiveRecord::RecordInvalid, AuditLog.new if kwargs[:action] == "inventory_permissions_update"

      original.call(*args, **kwargs)
    end
    before = role.reload.attributes.slice("permissions", "permission_scopes")

    save(permissions: role.permissions - %w[create_goods_receipts], scopes: role.permission_scopes.except("create_goods_receipts"),
         warehouses: { "view_goods_receipts" => [ main.id ] })

    expect(response).to have_http_status(:unprocessable_content)
    expect(role.reload.attributes.slice("permissions", "permission_scopes")).to eq(before)
    expect(PermissionRoleWarehouseScope.where(permission_role_id: role.id, permission: "create_goods_receipts")).to exist
    expect(AuditLog.where(auditable: role)).to be_empty
  end
end
