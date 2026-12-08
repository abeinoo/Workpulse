require "rails_helper"

# Saving branch scopes through the role services (CreateRole / UpdateRole →
# RoleScopeSave → RoleBranchScopes.replace!) and the grant-breadth guard
# (PermissionGrants) — 2026-12-06.
RSpec.describe OrganizationAccess::RoleBranchScopes do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, business: business).tap { business.update!(owner: _1) } }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr") }
  let!(:foreign) { create(:branch, business: other, name: "Foreign") }

  def create_role(actor, scopes, branch_scopes: {}, permissions: nil)
    OrganizationAccess::CreateRole.new(
      actor: actor,
      attributes: { name: "R #{SecureRandom.hex(3)}", permissions: permissions || scopes.keys.map(&:to_s),
                    permission_scopes: scopes.transform_keys(&:to_s) },
      branch_scopes: branch_scopes.transform_keys(&:to_s)
    ).call
  end

  def rows(role) = PermissionRoleBranchScope.where(permission_role_id: role.id).pluck(:permission, :branch_id).sort

  describe "the role: an explicit scope is mandatory" do
    it "refuses a scopable permission without a scope" do
      result = create_role(owner, {}, permissions: %w[view_expenses])
      expect(result).not_to be_ok
      expect(result.record.errors[:permission_scopes].join).to include(I18n.t("admin.permission_roles.permissions.view_expenses"))
    end

    it "refuses the retired values and unknown strings (never mapped)" do
      %w[branch area business business_wide self_only galaxy].each do |legacy|
        result = create_role(owner, { view_expenses: legacy })
        expect(result).not_to be_ok, legacy
      end
    end

    it "refuses Personal Data Only where the minimum is a branch" do
      expect(create_role(owner, { view_daily_reconciliation: "self" })).not_to be_ok
    end

    it "fills role-type defaults with the narrowest explicit scope, never a broader one" do
      role = business.permission_roles.create!(name: "Typed", role_type: "branch_manager")
      scoped = role.permissions & PermissionRole::SCOPABLE_PERMISSIONS
      expect(scoped).not_to be_empty
      expect(scoped.map { role.scope_for(_1) }.uniq - %w[self selected_branches]).to be_empty
      expect(rows(role)).to eq([])
    end
  end

  describe "Selected Branches lists" do
    it "saves exactly the submitted branches, per permission, and audits it" do
      result = create_role(owner, { view_expenses: "selected_branches", view_employees: "selected_branches" },
                           branch_scopes: { view_expenses: [ shubra.id ], view_employees: [ shubra.id, nasr.id ] })
      expect(result).to be_ok
      expect(rows(result.record)).to eq([ [ "view_employees", shubra.id ], [ "view_employees", nasr.id ], [ "view_expenses", shubra.id ] ].sort)
      entry = AuditLog.where(auditable: result.record, action: described_class::AUDIT_ACTION).last
      expect(entry.changes_json["selected_branches"]["view_employees"]["added"]).to eq([ shubra.id, nasr.id ].sort)
      expect(entry.changes_json["scopes"]["view_expenses"]).to eq([ nil, "selected_branches" ])
    end

    it "keeps an empty list empty (no branch), never unrestricted" do
      result = create_role(owner, { view_expenses: "selected_branches" }, branch_scopes: { view_expenses: [] })
      expect(result).to be_ok
      expect(rows(result.record)).to eq([])
      holder = create(:user, business: business, permission_role: result.record)
      expect(OrganizationAccess::BranchAccess.for(holder, :view_expenses).branch_ids).to eq([])
    end

    it "rejects a branch of another business, and writes nothing" do
      result = create_role(owner, { view_expenses: "selected_branches" }, branch_scopes: { view_expenses: [ foreign.id ] })
      expect(result).not_to be_ok
      expect(result.record).not_to be_persisted
      expect(PermissionRoleBranchScope.count).to eq(0)
    end

    it "rejects newly selecting an inactive branch, but keeps one already selected" do
      nasr.update_column(:active, false)
      expect(create_role(owner, { view_expenses: "selected_branches" }, branch_scopes: { view_expenses: [ nasr.id ] })).not_to be_ok

      nasr.update_column(:active, true)
      role = create_role(owner, { view_expenses: "selected_branches" }, branch_scopes: { view_expenses: [ nasr.id ] }).record
      nasr.update_column(:active, false)
      updated = OrganizationAccess::UpdateRole.new(role.id, actor: owner, attributes: { description: "x" },
                                                                 branch_scopes: { "view_expenses" => [ nasr.id ] }).call
      expect(updated).to be_ok
      expect(rows(role)).to eq([ [ "view_expenses", nasr.id ] ])
    end

    it "removes the list when the scope changes or the permission is dropped" do
      role = create_role(owner, { view_expenses: "selected_branches" }, branch_scopes: { view_expenses: [ shubra.id ] }).record
      OrganizationAccess::UpdateRole.new(role.id, actor: owner, attributes: { permission_scopes: { "view_expenses" => "all_branches" } },
                                                  branch_scopes: { "view_expenses" => [ shubra.id ] }).call
      expect(rows(role)).to eq([])
    end
  end

  describe "grant breadth (unauthorized editors cannot widen access)" do
    let(:editor_role) do
      business.permission_roles.create!(
        name: "Editor", permissions: %w[manage_roles view_expenses view_employees],
        permission_scopes: { "view_expenses" => "selected_branches", "view_employees" => "current_shift_branch" }
      ).tap { |r| PermissionRoleBranchScope.create!(business_id: business.id, permission_role_id: r.id, permission: "view_expenses", branch_id: shubra.id) }
    end
    let(:editor) { create(:user, business: business, permission_role: editor_role) }

    it "only the owner can grant All Branches" do
      expect(create_role(editor, { view_expenses: "all_branches" })).not_to be_ok
      expect(create_role(owner, { view_expenses: "all_branches" })).to be_ok
    end

    it "a non-owner selects only branches inside their own access for that permission" do
      expect(create_role(editor, { view_expenses: "selected_branches" }, branch_scopes: { view_expenses: [ shubra.id ] })).to be_ok
      refused = create_role(editor, { view_expenses: "selected_branches" }, branch_scopes: { view_expenses: [ nasr.id ] })
      expect(refused).not_to be_ok
      expect(PermissionRole.where(name: refused.record.name)).not_to exist
    end

    it "a non-owner without All Branches cannot grant Current Shift Branch (it resolves to the holder's branch)" do
      expect(create_role(editor, { view_expenses: "current_shift_branch" })).not_to be_ok
      expect(create_role(editor, { view_expenses: "self" })).to be_ok
    end

    it "a non-owner cannot manage (edit or assign) a role broader than their own access" do
      broad = create_role(owner, { view_expenses: "all_branches" }).record
      expect(OrganizationAccess::PermissionGrants.manageable_role?(editor, broad)).to be(false)
      other_list = create_role(owner, { view_expenses: "selected_branches" }, branch_scopes: { view_expenses: [ nasr.id ] }).record
      expect(OrganizationAccess::PermissionGrants.manageable_role?(editor, other_list)).to be(false)
      own_list = create_role(owner, { view_expenses: "selected_branches" }, branch_scopes: { view_expenses: [ shubra.id ] }).record
      expect(OrganizationAccess::PermissionGrants.manageable_role?(editor, own_list)).to be(true)
    end

    it "cannot widen their own role" do
      result = OrganizationAccess::UpdateRole.new(editor_role.id, actor: editor,
                                                  attributes: { permission_scopes: { "view_expenses" => "all_branches",
                                                                                     "view_employees" => "current_shift_branch" } }).call
      expect(result).not_to be_ok
      expect(editor_role.reload.scope_for(:view_expenses)).to eq("selected_branches")
    end
  end

  describe "warehouse scopes stay independent" do
    it "never writes or reads warehouse scope rows" do
      warehouse = business.warehouses.create!(name: "Central", kind: "central")
      result = OrganizationAccess::CreateRole.new(
        actor: owner,
        attributes: { name: "Mixed", permissions: %w[view_products view_expenses],
                      permission_scopes: { "view_products" => "selected_warehouses", "view_expenses" => "selected_branches" } },
        warehouse_scopes: { "view_products" => [ warehouse.id ] }, branch_scopes: { "view_expenses" => [ shubra.id ] }
      ).call
      expect(result).to be_ok
      expect(PermissionRoleWarehouseScope.where(permission_role_id: result.record.id).pluck(:permission, :warehouse_id)).to eq([ [ "view_products", warehouse.id ] ])
      expect(rows(result.record)).to eq([ [ "view_expenses", shubra.id ] ])
    end
  end
end
