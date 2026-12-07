require "rails_helper"

# The legacy role → branch scope migration (2026-12-06): the report is
# read-only and nothing is ever mapped automatically; apply! migrates only
# fully-decided roles, through the audited role save, in the owner's name.
RSpec.describe OrganizationAccess::LegacyBranchScopeMigration do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, business: business).tap { business.update!(owner: _1) } }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr") }

  # A role saved before the redesign: its stored values bypass validation.
  def legacy_role(scopes, permissions: scopes.keys)
    role = business.permission_roles.create!(name: "Legacy #{SecureRandom.hex(3)}", permissions: permissions.map(&:to_s),
                                             permission_scopes: permissions.to_h { [ _1.to_s, PermissionRole.narrowest_scope_for(_1) ] })
    role.update_column(:permission_scopes, scopes.transform_keys(&:to_s).compact)
    role
  end

  def holder(role) = create(:user, business: business, permission_role: role)

  # The retirement migration's audit snapshot (the manager columns are gone).
  def snapshot!(branch, branch_manager: nil, area_manager: nil)
    AuditLog.create!(actor: owner, business: business, auditable: branch, action: described_class::SNAPSHOT_ACTION,
                     changes_json: {}, metadata: { "branch_manager_id" => branch_manager&.id, "area_manager_id" => area_manager&.id })
  end

  describe ".report (read-only)" do
    it "rebuilds each holder's VERIFIED old reach and judges every new scope per holder, changing nothing" do
      role    = legacy_role({ view_employees: "branch", view_payroll: "business", view_requests: nil })
      manager = holder(role)
      snapshot!(shubra, branch_manager: manager)
      create(:shift_assignment, user: manager, branch: nasr, effective_from: 1.month.ago.to_date)

      expect {
        entry = described_class.report(business_ids: [ business.id ]).find { _1.role_id == role.id }
        perms = entry.permissions.index_by(&:permission)

        expect(perms["view_employees"]).to have_attributes(stored: "branch", status: :legacy)
        expect(perms["view_employees"].old_access[manager.id]).to have_attributes(kind: :branches, branch_ids: [ shubra.id ])
        csb = perms["view_employees"].candidates["current_shift_branch"][:holders][manager.id]
        expect(csb).to include(reach: [ nasr.id ], verdict: :mixed, gained: [ nasr.id ], lost: [ shubra.id ])
        expect(perms["view_payroll"].old_access[manager.id].kind).to eq(:all)
        expect(perms["view_requests"]).to have_attributes(stored: nil, status: :missing)
        expect(entry.needs_decision.map(&:permission)).to contain_exactly("view_employees", "view_payroll", "view_requests")

        markdown = OrganizationAccess::LegacyBranchScopeReport.render([ entry ])
        expect(markdown).to include("DECISION REQUIRED", "Shubra", "Nasr", "Verified old reach")
      }.not_to change { [ PermissionRole.pluck(:permission_scopes), PermissionRoleBranchScope.count, AuditLog.count ] }
    end

    it "never offers a union list when holders reached different branches" do
      role = legacy_role({ view_employees: "branch" })
      a = holder(role)
      b = holder(role)
      snapshot!(shubra, branch_manager: a)
      snapshot!(nasr, branch_manager: b)

      perm = described_class.report(business_ids: [ business.id ]).find { _1.role_id == role.id }
                            .permissions.find { _1.permission == "view_employees" }
      expect(perm.old_access[a.id].branch_ids).to eq([ shubra.id ])
      expect(perm.old_access[b.id].branch_ids).to eq([ nasr.id ])
      selected = perm.candidates["selected_branches"]
      expect(selected[:selected_branch_ids]).to be_nil
      expect(selected[:holders].values.map { _1[:verdict] }.uniq).to eq([ :not_offered ])
    end

    it "reproduces own shift days for reconciliation and finds that an empty Selected Branches list preserves them" do
      role = legacy_role({ view_daily_reconciliation: "branch" }, permissions: %w[view_daily_reconciliation])
      receptionist = holder(role)
      create(:shift_assignment, user: receptionist, branch: nasr, effective_from: Date.new(2026, 1, 1), effective_to: Date.new(2026, 1, 31))
      create(:shift_assignment, user: receptionist, branch: shubra, effective_from: 1.week.ago.to_date)

      perm = described_class.report(business_ids: [ business.id ]).find { _1.role_id == role.id }.permissions.sole
      old  = perm.old_access[receptionist.id]
      expect(old.kind).to eq(:own_shift_days)
      expect(old.own_days.map { [ _1[:branch_id], _1[:effective_from], _1[:effective_to] ] })
        .to contain_exactly([ nasr.id, Date.new(2026, 1, 1), Date.new(2026, 1, 31) ], [ shubra.id, 1.week.ago.to_date, nil ])
      expect(perm.candidates["selected_branches"][:selected_branch_ids]).to eq([])
      expect(perm.candidates["selected_branches"][:holders][receptionist.id][:verdict]).to eq(:preserves)
      expect(perm.candidates["current_shift_branch"][:holders][receptionist.id][:verdict]).to eq(:expands)
    end

    it "reports an unset reconciliation scope as fail-open, and Current Shift Branch as closing it" do
      role = legacy_role({ view_daily_reconciliation: nil }, permissions: %w[view_daily_reconciliation])
      manager = holder(role)
      create(:shift_assignment, user: manager, branch: shubra, effective_from: 1.week.ago.to_date)

      perm = described_class.report(business_ids: [ business.id ]).find { _1.role_id == role.id }.permissions.sole
      expect(perm.old_access[manager.id].kind).to eq(:all_fail_open)
      expect(perm.candidates["current_shift_branch"][:holders][manager.id]).to include(verdict: :reduces, fail_open_closed: true)
    end

    it "reports a laundry permission's old reach through today's shift branch" do
      role = legacy_role({ view_towel_balances: "branch" }, permissions: %w[view_towel_balances])
      receptionist = holder(role)
      create(:shift_assignment, user: receptionist, branch: nasr, effective_from: 1.week.ago.to_date)

      perm = described_class.report(business_ids: [ business.id ]).find { _1.role_id == role.id }.permissions.sole
      expect(perm.old_access[receptionist.id]).to have_attributes(kind: :branches, branch_ids: [ nasr.id ])
      expect(perm.candidates["current_shift_branch"][:holders][receptionist.id][:verdict]).to eq(:preserves)
    end
  end

  describe ".apply!" do
    let(:owner_of) { ->(role) { role.business.owner } }

    it "migrates a fully decided role through the audited save, with its Selected Branches" do
      role = legacy_role({ view_employees: "branch", view_payroll: "business" })
      decisions = { role.id => { "view_employees" => { "scope" => "selected_branches", "branch_ids" => [ shubra.id ] },
                                 "view_payroll"   => { "scope" => "all_branches" } } }

      result = described_class.apply!(decisions: decisions, actor_for: owner_of)

      expect(result.migrated).to eq([ role.id ])
      expect(role.reload.permission_scopes).to include("view_employees" => "selected_branches", "view_payroll" => "all_branches")
      expect(PermissionRoleBranchScope.where(permission_role_id: role.id).pluck(:permission, :branch_id)).to eq([ [ "view_employees", shubra.id ] ])
      expect(AuditLog.where(auditable: role, action: described_class::AUDIT_ACTION)).to exist
      expect(AuditLog.where(auditable: role, action: OrganizationAccess::RoleBranchScopes::AUDIT_ACTION)).to exist
    end

    it "skips a role with an undecided legacy permission — it stays fail-closed and unchanged" do
      role = legacy_role({ view_employees: "branch", view_payroll: "business" })
      result = described_class.apply!(decisions: { role.id => { "view_employees" => { "scope" => "self" } } }, actor_for: owner_of)

      expect(result.migrated).to be_empty
      expect(result.skipped[role.id]).to eq(undecided: [ "view_payroll" ])
      expect(role.reload.permission_scopes).to eq("view_employees" => "branch", "view_payroll" => "business")
    end

    it "refuses an invalid decision (e.g. a branch of another business) and writes nothing" do
      role    = legacy_role({ view_employees: "branch" })
      foreign = create(:branch)
      result  = described_class.apply!(decisions: { role.id => { "view_employees" => { "scope" => "selected_branches",
                                                                                        "branch_ids" => [ foreign.id ] } } },
                                       actor_for: owner_of)
      expect(result.migrated).to be_empty
      expect(role.reload.permission_scopes).to eq("view_employees" => "branch")
      expect(PermissionRoleBranchScope.count).to eq(0)
    end

    it "only ever acts as the business owner" do
      role = legacy_role({ view_employees: "branch" })
      result = described_class.apply!(decisions: { role.id => { "view_employees" => { "scope" => "self" } } },
                                      actor_for: ->(_) { create(:user, business: business) })
      expect(result.skipped[role.id]).to eq(:no_owner)
    end
  end
end
