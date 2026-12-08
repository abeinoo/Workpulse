require "rails_helper"

# Pilot 5 — membership contract, M3: EmployeeScope and BranchScope read branch
# membership only through OrganizationAccess::MembershipProvider. A planted
# provider proves the routing (results follow the provider, not shift
# assignments); behaviour stays pinned by the M1 characterization in
# spec/characterization/organization_access/*membership*_spec.rb.
RSpec.describe "Organization & Access scopes route membership through the contract" do
  let(:business) { create(:business) }
  let(:shift)    { create(:shift, :hour_based, business: business) }
  let!(:branch_a) { create(:branch, business: business) }
  let!(:branch_b) { create(:branch, business: business) }
  let!(:branch_c) { create(:branch, business: business) }
  let(:manager)  { create(:user, business: business) }
  let(:staff)    { create(:user, business: business) }
  let(:assigned) { create(:user, business: business) }
  let(:planted)  { create(:user, business: business) } # holds no shift assignment at all

  def assign(user, branch) = create(:shift_assignment, user: user, branch: branch, shift: shift, effective_from: 1.month.ago.to_date)

  # Swaps the registered provider for one example and always restores it.
  def with_provider(provider)
    original = OrganizationAccess::MembershipProvider.instance_variable_get(:@provider)
    OrganizationAccess::MembershipProvider.instance_variable_set(:@provider, provider)
    yield
  ensure
    OrganizationAccess::MembershipProvider.instance_variable_set(:@provider, original)
  end

  def provider_returning(member_ids: User.none.select(:id), branch_ids: [])
    double("membership provider", current_member_ids: member_ids, current_branch_ids: branch_ids)
  end

  # 2026-12-06: the manager reaches branch_a through a Selected Branches scope
  # (branch access comes only from Permission Role branch scopes).
  before do
    role = create(:permission_role, business: business, permissions: %w[view_employees],
                                    permission_scopes: { "view_employees" => "selected_branches" })
    manager.update_column(:permission_role_id, role.id)
    manage_branch!(manager, branch_a)
    assign(assigned, branch_a)
  end

  def members(user) = EmployeeScope.new(User.find(user.id)).for_permission(:view_employees)

  describe "EmployeeScope" do
    it "takes its members from the contract, not from shift assignments" do
      provider = provider_returning(member_ids: User.where(id: planted.id).select(:id))

      with_provider(provider) { expect(members(manager)).to contain_exactly(planted) }
      expect(provider).to have_received(:current_member_ids).with([ branch_a.id ])
    end

    it "keeps business isolation on top of the contract's ids (EmployeeScope.base)" do
      outsider = create(:user, business: create(:business))
      provider = provider_returning(member_ids: User.where(id: [ planted.id, outsider.id ]).select(:id))

      with_provider(provider) { expect(members(manager)).to contain_exactly(planted) }
    end

    it "asks nothing of the contract for an All Branches scope or with no branches to resolve" do
      provider = provider_returning
      wide = create(:user, business: business, permission_role: create(:permission_role, business: business,
                    permissions: %w[view_employees], permission_scopes: { "view_employees" => "all_branches" }))

      with_provider(provider) do
        members(wide).to_a
        members(staff).to_a # no role: no branch
      end
      expect(provider).not_to have_received(:current_member_ids)
    end

    it "with the registered Workforce provider: same members and the same IN (subquery) SQL as before" do
      relation = members(manager)

      expect(relation).to contain_exactly(assigned)
      expect(relation.to_sql).to include('IN (SELECT "shift_assignments"."user_id" FROM "shift_assignments"')
    end
  end

  describe "BranchScope" do
    it "never consults the membership contract: Current Shift Branch is the effective shift branch (User#effective_branch_on)" do
      role = create(:permission_role, business: business, permissions: %w[view_expenses],
                                      permission_scopes: { "view_expenses" => "current_shift_branch" })
      staff.update_column(:permission_role_id, role.id)
      assign(staff, branch_a)
      provider = provider_returning(branch_ids: [ branch_c.id ])

      with_provider(provider) { expect(BranchScope.new(User.find(staff.id)).for_permission(:view_expenses)).to eq([ branch_a.id ]) }
      expect(provider).not_to have_received(:current_branch_ids)
    end
  end

  it "Organization & Access scope code names neither BranchMembership nor ShiftAssignment" do
    %w[app/services/employee_scope.rb app/services/branch_scope.rb app/services/organization_access/branch_access.rb].each do |path|
      code = File.read(Rails.root.join(path)).each_line.reject { |line| line.lstrip.start_with?("#") }.join
      expect(code).not_to match(/\bBranchMembership\b|\bShiftAssignment\b|\.shift_assignments\b/), path
    end
    employee_scope = File.read(Rails.root.join("app/services/employee_scope.rb"))
    expect(employee_scope).to include("OrganizationAccess::MembershipProvider.current_member_ids(")
  end
end
