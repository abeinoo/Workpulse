require "rails_helper"

# Role Edit — the inventory warehouse scope of each warehouse-scopable
# permission, the ONLY source of inventory warehouse access (2026-11-27):
# Branch Warehouse or Selected Warehouses, chosen explicitly (no Default, no
# All Warehouses; a role is not saved without one). Rendering, saving,
# validation, per-permission grant breadth, atomicity and the show page.
RSpec.describe "Role Edit inventory warehouse scopes", type: :request do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }

  let!(:central)   { business.warehouses.create!(name: "Central Store", kind: "central") }
  let!(:shubra)    { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:shubra_wh) { business.warehouses.create!(name: "Shubra WH", kind: "branch", branch: shubra) }
  let!(:nasr)      { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:nasr_wh)   { business.warehouses.create!(name: "Nasr WH", kind: "branch", branch: nasr) }
  let!(:foreign)   { other.warehouses.create!(name: "Foreign Store") }

  let!(:role) do
    business.permission_roles.create!(name: "Storekeepers", permissions: %w[view_goods_receipts approve_goods_receipts view_employees],
                                      permission_scopes: { "view_goods_receipts" => "branch_warehouse",
                                                           "approve_goods_receipts" => "branch_warehouse" })
  end

  def save(permissions: role.permissions, scopes: {}, warehouses: {})
    patch admin_permission_role_path(role), params: { permission_role: {
      name: role.name, permissions: permissions, permission_scopes: scopes,
      warehouse_scopes: warehouses.transform_values { |ids| [ "" ] + ids.map(&:to_s) }
    } }
  end

  def html = Nokogiri::HTML(response.body)

  # A non-owner role editor whose own approve_goods_receipts / view_goods_receipts
  # scopes select only Shubra WH.
  def narrow_admin
    admin_role = inventory_role!(business, name: "Admins", permissions: %w[manage_roles view_goods_receipts approve_goods_receipts view_employees],
                                           warehouses: [ shubra_wh ])
    create(:user, business: business).tap { |u| u.update_column(:permission_role_id, admin_role.id) }
  end

  # The non-owner examples edit a role inside the editor's reach: a Branch
  # Warehouse role (like `role`) is owner-only to manage (I1,
  # role_warehouse_scope_breadth_spec.rb).
  def in_reach!
    role.update!(permission_scopes: role.permission_scopes.merge("view_goods_receipts" => "selected_warehouses",
                                                                 "approve_goods_receipts" => "selected_warehouses"))
    select_warehouses!(role, [ shubra_wh ], permissions: %w[view_goods_receipts approve_goods_receipts])
  end

  describe "edit / new" do
    before { sign_in owner }

    it "renders new, edit and a refused save's re-render for a role with inventory permissions" do
      get new_admin_permission_role_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("permission_role[permission_scopes][approve_goods_receipts]")

      get edit_admin_permission_role_path(role)
      expect(response).to have_http_status(:ok)

      save(scopes: { "view_goods_receipts" => "branch_warehouse", "approve_goods_receipts" => "" }) # refused: missing scope
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include('data-testid="warehouse-scope-approve_goods_receipts"')
    end

    it "offers exactly a prompt, Branch Warehouse and Selected Warehouses — no Default, no All Warehouses" do
      get edit_admin_permission_role_path(role)

      select = html.at_css("select[name='permission_role[permission_scopes][approve_goods_receipts]']")
      options = select.css("option")
      expect(options.map { _1["value"] }).to eq([ "", "branch_warehouse", "selected_warehouses" ])
      expect(options.first.text).to eq(I18n.t("admin.permission_roles.warehouse_scope.prompt"))
      expect(select.at_css("option[selected]")["value"]).to eq("branch_warehouse")
      expect(response.body).not_to include("all_warehouses")
      expect(html.at_css("select[name='permission_role[permission_scopes][view_employees]']").css("option").map { _1["value"] })
        .not_to include("branch_warehouse")
      expect(html.at_css("select[name='permission_role[permission_scopes][manage_suppliers]']")).to be_nil
      # Manage Products: the same two options (its scope is optional).
      expect(html.at_css("select[name='permission_role[permission_scopes][manage_products]']").css("option").map { _1["value"] })
        .to eq([ "", "branch_warehouse", "selected_warehouses" ])
    end

    # P6.2: one shared picker lists, per permission, the warehouses grantable
    # for it; the row itself carries only its selected ids.
    def offered_in_picker(perm)
      html.css("[data-testid='scope-picker'] [data-inventory-scope-picker-target='option']")
          .select { _1["data-grantable-for"].split.include?(perm) }.map { _1["data-id"].to_i }
    end

    it "lists the owner every warehouse with branch context in the shared picker" do
      get edit_admin_permission_role_path(role)

      expect(html.css("[data-testid='scope-picker']").size).to eq(1)
      expect(offered_in_picker("approve_goods_receipts")).to contain_exactly(central.id, shubra_wh.id, nasr_wh.id)
      expect(html.at_css("[data-testid='scope-picker']").text).to include("Shubra WH", "Shubra", "Nasr WH")
      row = html.at_css("[data-testid='warehouse-scope-approve_goods_receipts']")
      expect(row.css("input[data-scope-id]")).to be_empty # Branch warehouse: no list carried
    end

    it "offers a non-owner editor, per permission, only the warehouses that permission's own scope reaches for them" do
      in_reach!
      sign_in narrow_admin
      get edit_admin_permission_role_path(role)

      expect(offered_in_picker("approve_goods_receipts")).to eq([ shubra_wh.id ])
      # A permission the editor holds no scope for offers nothing.
      expect(offered_in_picker("create_goods_receipts")).to be_empty
    end
  end

  describe "update" do
    before { sign_in owner }

    it "saves an explicit scope per permission" do
      save(scopes: { "approve_goods_receipts" => "branch_warehouse", "view_goods_receipts" => "selected_warehouses" },
           warehouses: { "view_goods_receipts" => [ central.id ] })
      expect(response).to redirect_to(admin_permission_role_path(role))
      expect(role.reload.warehouse_scopes).to eq("approve_goods_receipts" => "branch_warehouse", "view_goods_receipts" => "selected_warehouses")
    end

    it "refuses a missing, blank, Default or All Warehouses scope and saves nothing" do
      [ {}, { "view_goods_receipts" => "" }, { "view_goods_receipts" => "default" }, { "view_goods_receipts" => "all_warehouses" },
        { "view_goods_receipts" => "business" } ].each do |scopes|
        save(scopes: { "approve_goods_receipts" => "branch_warehouse" }.merge(scopes))
        expect(response).to have_http_status(:unprocessable_content), scopes.inspect
      end
      expect(role.reload.warehouse_scopes).to eq("view_goods_receipts" => "branch_warehouse", "approve_goods_receipts" => "branch_warehouse")
    end

    it "explains which permission needs a scope" do
      save(permissions: role.permissions + %w[confirm_goods_receipts],
           scopes: { "view_goods_receipts" => "branch_warehouse", "approve_goods_receipts" => "branch_warehouse" })
      expect(response.body).to include(I18n.t("admin.permission_roles.permissions.confirm_goods_receipts"))
      expect(role.reload.permissions).not_to include("confirm_goods_receipts")
    end

    it "refuses Selected Warehouses with no warehouse, and saves nothing of the role" do
      save(permissions: role.permissions + %w[confirm_goods_receipts],
           scopes: { "view_goods_receipts" => "branch_warehouse", "approve_goods_receipts" => "selected_warehouses",
                     "confirm_goods_receipts" => "branch_warehouse" })

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Select at least one warehouse")
      expect(role.reload.permissions).not_to include("confirm_goods_receipts")
    end

    it "drops the scope and selection when the permission is unchecked" do
      save(scopes: { "view_goods_receipts" => "branch_warehouse", "approve_goods_receipts" => "selected_warehouses" },
           warehouses: { "approve_goods_receipts" => [ nasr_wh.id ] })
      save(permissions: %w[view_goods_receipts view_employees], scopes: { "view_goods_receipts" => "branch_warehouse" })

      expect(role.reload.permission_scopes).to eq("view_goods_receipts" => "branch_warehouse")
      expect(PermissionRoleWarehouseScope.where(permission_role_id: role.id)).to be_empty
    end

    describe "Selected Warehouses" do
      it "saves several warehouses for one permission, audited, and the holder reaches exactly them for it only" do
        holder = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
        expect do
          save(scopes: { "view_goods_receipts" => "branch_warehouse", "approve_goods_receipts" => "selected_warehouses" },
               warehouses: { "approve_goods_receipts" => [ shubra_wh.id, nasr_wh.id ] })
        end.to change(AuditLog.where(auditable: role, action: "warehouse_scopes_update"), :count).by(1)

        expect(response).to redirect_to(admin_permission_role_path(role))
        expect(OrganizationAccess::RoleWarehouseScopes.selections_for(role: role.reload))
          .to eq("approve_goods_receipts" => [ shubra_wh.id, nasr_wh.id ].sort)
        user = User.find(holder.id)
        expect(user.inventory_warehouse_ids(:approve_goods_receipts)).to eq([ shubra_wh.id, nasr_wh.id ].sort)
        expect(user.inventory_warehouse_ids(:view_goods_receipts)).to eq([]) # its own Branch scope: no shift
      end

      it "re-renders the row carrying the saved warehouses, summarised on its chip" do
        save(scopes: { "view_goods_receipts" => "branch_warehouse", "approve_goods_receipts" => "selected_warehouses" },
             warehouses: { "approve_goods_receipts" => [ nasr_wh.id ] })
        get edit_admin_permission_role_path(role)

        row = html.at_css("[data-testid='warehouse-scope-approve_goods_receipts']")
        expect(row.css("input[data-scope-id]").map { _1["value"].to_i }).to eq([ nasr_wh.id ])
        expect(row.at_css("input[data-scope-id]")["name"]).to eq("permission_role[warehouse_scopes][approve_goods_receipts][]")
        expect(row.at_css("[data-testid='scope-chip-approve_goods_receipts']").text.squish)
          .to include(I18n.t("admin.permission_roles.warehouse_scope.chip.selected", count: 1))
      end

      it "refuses another business's warehouse, the transit warehouse and an unknown id, saving nothing" do
        transit = Inventory::TransitWarehouse.for!(business, actor: owner)
        [ foreign.id, transit.id, 0 ].each do |bad|
          save(scopes: { "view_goods_receipts" => "branch_warehouse", "approve_goods_receipts" => "selected_warehouses" },
               warehouses: { "approve_goods_receipts" => [ bad ] })
          expect(response).to have_http_status(:unprocessable_content)
        end
        expect(PermissionRoleWarehouseScope.where(permission_role_id: role.id)).to be_empty
        expect(role.reload.warehouse_scopes["approve_goods_receipts"]).to eq("branch_warehouse")
      end

      it "refuses a non-owner selecting a warehouse outside that permission's own reach for them" do
        in_reach!
        sign_in narrow_admin
        save(scopes: { "view_goods_receipts" => "selected_warehouses", "approve_goods_receipts" => "selected_warehouses" },
             warehouses: { "view_goods_receipts" => [ shubra_wh.id ], "approve_goods_receipts" => [ nasr_wh.id ] })
        expect(response).to have_http_status(:unprocessable_content)
        expect(OrganizationAccess::RoleWarehouseScopes.selections_for(role: role.reload))
          .to eq("view_goods_receipts" => [ shubra_wh.id ], "approve_goods_receipts" => [ shubra_wh.id ])
      end

      it "lets a non-owner select a warehouse their own scope for that permission reaches" do
        in_reach!
        sign_in narrow_admin
        save(scopes: { "view_goods_receipts" => "selected_warehouses", "approve_goods_receipts" => "selected_warehouses" },
             warehouses: { "view_goods_receipts" => [ shubra_wh.id ], "approve_goods_receipts" => [ shubra_wh.id ] })
        expect(response).to redirect_to(admin_permission_role_path(role))
      end
    end
  end

  describe "show" do
    it "shows the configured warehouse scope next to the permission" do
      sign_in owner
      get admin_permission_role_path(role)
      expect(html.at_css("[data-testid='warehouse-scope-chip-approve_goods_receipts']").text).to include("Branch warehouse")
    end
  end
end
