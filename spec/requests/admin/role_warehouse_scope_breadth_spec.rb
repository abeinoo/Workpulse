require "rails_helper"

# I1 (owner decision 2026-11-28): a non-owner role editor can never widen
# inventory warehouse access beyond their own, per permission —
#   * Branch Warehouse is owner-only (it resolves to whatever branch the holder
#     works at, which can be outside the editor's reach);
#   * Selected Warehouses only within the editor's own reach for THAT permission;
#   * the same rule gates assigning a role to an employee (role screen and
#     employee form) and managing a role that is already broader;
# enforced server-side; a refused change saves nothing; owners are unaffected.
RSpec.describe "Role warehouse scope breadth (I1)", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:shubra_wh) { business.warehouses.create!(name: "Shubra WH", kind: "branch", branch: shubra) }
  let!(:nasr_wh)   { business.warehouses.create!(name: "Nasr WH", kind: "branch", branch: nasr) }
  let!(:central)   { business.warehouses.create!(name: "Central", kind: "central") }

  # Non-owner editor. view_goods_receipts reaches Shubra WH + Central;
  # approve_goods_receipts reaches Shubra WH only (per-permission reach).
  let(:narrow_admin) do
    role = inventory_role!(business, name: "Admins",
                                     permissions: %w[manage_roles manage_employees view_employees view_goods_receipts approve_goods_receipts],
                                     permission_scopes: { "view_employees" => "all_branches", "manage_employees" => "all_branches" })
    select_warehouses!(role, [ shubra_wh, central ], permissions: %w[view_goods_receipts])
    select_warehouses!(role, [ shubra_wh ], permissions: %w[approve_goods_receipts])
    create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
  end

  # A role the narrow admin may manage: everything inside their reach.
  let!(:clerks) do
    role = inventory_role!(business, name: "Clerks", permissions: %w[view_goods_receipts approve_goods_receipts])
    select_warehouses!(role, [ shubra_wh ], permissions: %w[view_goods_receipts approve_goods_receipts])
    role
  end
  let(:employee) { create(:user, business: business, first_name: "Mona") }

  def scope_rows(role) = PermissionRoleWarehouseScope.where(permission_role_id: role.id).order(:permission, :warehouse_id).pluck(:permission, :warehouse_id)
  def snapshot(role) = role.reload.attributes.slice("name", "permissions", "permission_scopes").merge("rows" => scope_rows(role))
  def scope_audits(role) = AuditLog.where(auditable: role, action: "warehouse_scopes_update")

  def save_role(role, name: role.name, permissions: role.permissions, scopes:, warehouses: {})
    patch admin_permission_role_path(role), params: { permission_role: {
      name: name, permissions: permissions, permission_scopes: scopes,
      warehouse_scopes: warehouses.transform_values { |ids| [ "" ] + ids.map(&:to_s) }
    } }
  end

  def clerk_scopes(view:, approve: "selected_warehouses") = { "view_goods_receipts" => view, "approve_goods_receipts" => approve }

  describe "editing a role (non-owner)" do
    before { sign_in narrow_admin }

    it "refuses Branch Warehouse (C1 scenario 1) and saves nothing — an employee on a Nasr shift gains no Nasr access" do
      before = snapshot(clerks)
      save_role(clerks, scopes: clerk_scopes(view: "branch_warehouse"), warehouses: { "approve_goods_receipts" => [ shubra_wh.id ] })

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(CGI.escapeHTML(I18n.t("admin.permission_roles.errors.warehouse_scope.branch_warehouse_owner_only",
                                                              permission: I18n.t("admin.permission_roles.permissions.view_goods_receipts"))))
      expect(snapshot(clerks)).to eq(before)
      expect(scope_audits(clerks)).to be_empty

      clerk = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, clerks.id) }
      create(:shift_assignment, user: clerk, branch: nasr)
      expect(User.find(clerk.id).inventory_warehouse_ids(:view_goods_receipts)).to eq([ shubra_wh.id ])
    end

    it "refuses creating a role with Branch Warehouse — no role is created" do
      expect do
        post admin_permission_roles_path, params: { permission_role: {
          name: "Floaters", permissions: %w[view_goods_receipts], permission_scopes: { "view_goods_receipts" => "branch_warehouse" }
        } }
      end.not_to change(PermissionRole, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "allows Selected Warehouses inside the editor's reach for that permission" do
      save_role(clerks, scopes: clerk_scopes(view: "selected_warehouses"),
                        warehouses: { "view_goods_receipts" => [ shubra_wh.id, central.id ], "approve_goods_receipts" => [ shubra_wh.id ] })

      expect(response).to redirect_to(admin_permission_role_path(clerks))
      expect(scope_rows(clerks)).to contain_exactly([ "approve_goods_receipts", shubra_wh.id ], [ "view_goods_receipts", shubra_wh.id ],
                                                    [ "view_goods_receipts", central.id ])
    end

    it "refuses a Selected warehouse outside the editor's reach and saves nothing" do
      before = snapshot(clerks)
      save_role(clerks, scopes: clerk_scopes(view: "selected_warehouses"),
                        warehouses: { "view_goods_receipts" => [ shubra_wh.id, nasr_wh.id ], "approve_goods_receipts" => [ shubra_wh.id ] })

      expect(response).to have_http_status(:unprocessable_content)
      expect(snapshot(clerks)).to eq(before)
    end

    it "judges each permission on its own: Central is in view_goods_receipts's reach, not approve_goods_receipts'" do
      before = snapshot(clerks)
      save_role(clerks, scopes: clerk_scopes(view: "selected_warehouses"),
                        warehouses: { "view_goods_receipts" => [ central.id ], "approve_goods_receipts" => [ central.id ] })

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(CGI.escapeHTML(I18n.t("admin.permission_roles.errors.warehouse_scope.outside_reach",
                                                              permission: I18n.t("admin.permission_roles.permissions.approve_goods_receipts"))))
      expect(snapshot(clerks)).to eq(before)
    end

    it "is atomic: a name, a new permission and an out-of-reach selection submitted together — none of it is saved" do
      before = snapshot(clerks)
      save_role(clerks, name: "Renamed", permissions: clerks.permissions + %w[view_employees],
                        scopes: clerk_scopes(view: "selected_warehouses"),
                        warehouses: { "view_goods_receipts" => [ nasr_wh.id ], "approve_goods_receipts" => [ shubra_wh.id ] })

      expect(response).to have_http_status(:unprocessable_content)
      expect(snapshot(clerks)).to eq(before)
      expect(scope_audits(clerks)).to be_empty
    end

    it "cannot edit a role an owner already made broader (Branch Warehouse or a warehouse outside their reach), even its name" do
      broad_branch = inventory_role!(business, name: "Branch staff", permissions: %w[view_goods_receipts],
                                               permission_scopes: { "view_goods_receipts" => "branch_warehouse" })
      broad_selected = inventory_role!(business, name: "All stores", permissions: %w[view_goods_receipts], warehouses: [ shubra_wh, nasr_wh ])

      [ broad_branch, broad_selected ].each do |role|
        before = snapshot(role)
        get edit_admin_permission_role_path(role)
        expect(response).to redirect_to(root_path), role.name
        save_role(role, name: "Hijacked", scopes: role.permission_scopes,
                        warehouses: role == broad_selected ? { "view_goods_receipts" => [ shubra_wh.id ] } : {})
        expect(response).to redirect_to(root_path), role.name
        expect(snapshot(role)).to eq(before)
      end
    end

    it "offers Branch Warehouse disabled, with the reason, in Role Edit" do
      get edit_admin_permission_role_path(clerks)
      option = Nokogiri::HTML(response.body)
                       .at_css("select[name='permission_role[permission_scopes][view_goods_receipts]'] option[value='branch_warehouse']")
      expect(option["disabled"]).to be_present
      # P6.2: stated once, in the shared picker, whose Branch warehouse choice is disabled too.
      expect(response.body).to include('data-testid="warehouse-scope-branch-owner-only"')
      expect(Nokogiri::HTML(response.body).at_css("[data-testid='scope-picker-kind-branch_warehouse']")["disabled"]).to be_present
    end
  end

  describe "forged calls straight to the services (no form)" do
    it "refuses Branch Warehouse in UpdateRole and in the scope save itself, rolling back the role" do
      result = OrganizationAccess::UpdateRole.new(clerks.id, actor: narrow_admin,
                                                             attributes: { permission_scopes: clerk_scopes(view: "branch_warehouse") },
                                                             warehouse_scopes: { "approve_goods_receipts" => [ shubra_wh.id ] }).call
      expect(result).not_to be_ok
      expect(clerks.reload.warehouse_scopes["view_goods_receipts"]).to eq("selected_warehouses")

      # Defence in depth: even if a caller skipped RoleGrantCheck, the scope
      # save refuses inside the role transaction.
      before = snapshot(clerks)
      clerks.assign_attributes(permission_scopes: clerk_scopes(view: "branch_warehouse"))
      saved = OrganizationAccess::RoleWarehouseScopeSave.call(clerks, actor: narrow_admin,
                                                                      selections: { "approve_goods_receipts" => [ shubra_wh.id ] })
      expect(saved).to be(false)
      expect(snapshot(clerks)).to eq(before)
    end

    it "refuses an out-of-reach selection in CreateRole, creating nothing" do
      narrow_admin
      expect do
        result = OrganizationAccess::CreateRole.new(actor: narrow_admin,
                                                    attributes: { name: "Forged", permissions: %w[view_goods_receipts],
                                                                  permission_scopes: { "view_goods_receipts" => "selected_warehouses" } },
                                                    warehouse_scopes: { "view_goods_receipts" => [ nasr_wh.id ] }).call
        expect(result).not_to be_ok
      end.not_to change(PermissionRole, :count)
    end
  end

  describe "assigning a role to an employee (non-owner)" do
    let!(:broad) { inventory_role!(business, name: "Broad", permissions: %w[view_goods_receipts], warehouses: [ shubra_wh, nasr_wh ]) }
    let!(:branch_role) do
      inventory_role!(business, name: "Branch staff", permissions: %w[view_goods_receipts],
                                permission_scopes: { "view_goods_receipts" => "branch_warehouse" })
    end

    before { sign_in narrow_admin }

    it "refuses assigning a role with a warehouse outside the editor's reach (C1 scenario 2), on the role screen and the employee form" do
      expect(OrganizationAccess::PermissionGrants.can_change_role?(actor: narrow_admin, target: employee, from: nil, to: broad)).to be(false)

      post assign_user_admin_permission_role_path(broad), params: { user_id: employee.id }
      expect(response).to redirect_to(root_path)
      expect(employee.reload.permission_role_id).to be_nil

      patch admin_user_path(employee), params: { user: { first_name: "Mona", permission_role_id: broad.id } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(employee.reload.permission_role_id).to be_nil
      expect(employee.first_name).to eq("Mona")
    end

    it "refuses assigning a Branch Warehouse role" do
      post assign_user_admin_permission_role_path(branch_role), params: { user_id: employee.id }
      expect(employee.reload.permission_role_id).to be_nil

      patch admin_user_path(employee), params: { user: { permission_role_id: branch_role.id } }
      expect(employee.reload.permission_role_id).to be_nil
    end

    it "does not offer those roles in the employee form's role picker, and offers the in-reach one" do
      get edit_admin_user_path(employee)
      offered = Nokogiri::HTML(response.body).css("select[name='user[permission_role_id]'] option").map { _1["value"] }
      expect(offered).to include(clerks.id.to_s)
      expect(offered).not_to include(broad.id.to_s, branch_role.id.to_s)
    end

    it "assigns an in-reach role, on both screens" do
      post assign_user_admin_permission_role_path(clerks), params: { user_id: employee.id }
      expect(employee.reload.permission_role_id).to eq(clerks.id)

      other = create(:user, business: business)
      patch admin_user_path(other), params: { user: { permission_role_id: clerks.id } }
      expect(response).to redirect_to(admin_users_path)
      expect(other.reload.permission_role_id).to eq(clerks.id)
    end

    it "cannot move an employee off a broader role either (it is not theirs to manage)" do
      employee.update_column(:permission_role_id, broad.id)
      delete remove_user_admin_permission_role_path(broad), params: { user_id: employee.id }
      expect(employee.reload.permission_role_id).to eq(broad.id)

      patch admin_user_path(employee), params: { user: { permission_role_id: clerks.id } }
      expect(employee.reload.permission_role_id).to eq(broad.id)
    end
  end

  describe "the owner" do
    before { sign_in owner }

    it "may grant Branch Warehouse and any valid Selected Warehouses, and assign any role" do
      save_role(clerks, scopes: clerk_scopes(view: "branch_warehouse"), warehouses: { "approve_goods_receipts" => [ nasr_wh.id, central.id ] })
      expect(response).to redirect_to(admin_permission_role_path(clerks))
      expect(clerks.reload.warehouse_scopes).to eq("view_goods_receipts" => "branch_warehouse", "approve_goods_receipts" => "selected_warehouses")

      broad = inventory_role!(business, name: "Broad", permissions: %w[view_goods_receipts], warehouses: [ shubra_wh, nasr_wh ])
      post assign_user_admin_permission_role_path(broad), params: { user_id: employee.id }
      expect(employee.reload.permission_role_id).to eq(broad.id)
    end

    it "sees Branch Warehouse enabled with no owner-only note" do
      get edit_admin_permission_role_path(clerks)
      option = Nokogiri::HTML(response.body)
                       .at_css("select[name='permission_role[permission_scopes][view_goods_receipts]'] option[value='branch_warehouse']")
      expect(option["disabled"]).to be_nil
      expect(response.body).not_to include('data-testid="warehouse-scope-branch-owner-only"')
      expect(Nokogiri::HTML(response.body).at_css("[data-testid='scope-picker-kind-branch_warehouse']")["disabled"]).to be_nil
    end
  end

  describe "unrelated role management" do
    it "lets a non-owner keep editing and assigning roles without inventory permissions" do
      plain = business.permission_roles.create!(name: "Viewers", permissions: %w[view_employees])
      sign_in narrow_admin
      patch admin_permission_role_path(plain), params: { permission_role: { name: "Viewers 2", permissions: %w[view_employees] } }
      expect(response).to redirect_to(admin_permission_role_path(plain))
      post assign_user_admin_permission_role_path(plain), params: { user_id: employee.id }
      expect(employee.reload.permission_role_id).to eq(plain.id)
    end
  end
end
