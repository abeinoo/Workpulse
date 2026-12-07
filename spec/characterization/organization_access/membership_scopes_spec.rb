require "rails_helper"

# Characterization — the Organization & Access scopes where they touch
# Workforce membership, after the 2026-12-06 redesign (branch access only from
# Permission Role branch scopes, OrganizationAccess::BranchAccess):
# * Current Shift Branch is the user's effective shift branch on the business
#   day (User#effective_branch_on) — a temporary coverage wins over the regular
#   assignment; expired / future / inactive → none;
# * EmployeeScope membership edge cases (coverage, several branches, inactive,
#   other business, no role, owner);
# * ApplicationPolicy helpers take permissions, never scope values.
RSpec.describe "Characterization: Organization & Access scopes over Workforce membership" do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let(:shift)    { create(:shift, :hour_based, business: business) }
  let(:branch_a) { create(:branch, business: business) }
  let(:branch_b) { create(:branch, business: business) }
  let(:branch_c) { create(:branch, business: business) }

  def assign(user, branch, from: 1.month.ago.to_date, to: nil)
    create(:shift_assignment, user: user, branch: branch, shift: shift, effective_from: from, effective_to: to)
  end

  def cover(user, branch) = create(:shift_assignment, :temporary_coverage, user: user, branch: branch, shift: shift)

  def user_with(permissions = [], scopes: {})
    user = create(:user, business: business)
    return user if permissions.empty?

    role = create(:permission_role, business: business, permissions: permissions, permission_scopes: scopes)
    user.update_column(:permission_role_id, role.id)
    user.reload
  end

  describe "Current Shift Branch ≡ the effective shift branch on the business day" do
    let(:staff) { user_with(%w[view_expenses], scopes: { "view_expenses" => "current_shift_branch" }) }

    def shift_branch_ids(user) = BranchScope.new(User.find(user.id)).for_permission(:view_expenses)

    it "resolves the regular assignment's branch" do
      assign(staff, branch_a)
      expect(shift_branch_ids(staff)).to eq([ branch_a.id ])
    end

    it "a temporary coverage wins over the regular assignment (never both)" do
      assign(staff, branch_a)
      cover(staff, branch_c)
      expect(shift_branch_ids(staff)).to eq([ branch_c.id ])
    end

    it "ignores assignments that ended before, or start after, the current BUSINESS day" do
      today = BusinessDay.current(context: business)
      assign(staff, branch_a, from: today - 60, to: today - 1)
      assign(staff, branch_b, from: today + 1)
      expect(shift_branch_ids(staff)).to eq([])
    end

    it "self and Selected Branches are unaffected by membership" do
      assign(staff, branch_a)
      staff.permission_role.update_column(:permission_scopes, { "view_expenses" => "selected_branches" })
      expect(shift_branch_ids(staff)).to eq([])
      staff.permission_role.update_column(:permission_scopes, { "view_expenses" => "self" })
      expect(shift_branch_ids(staff)).to eq([])
    end
  end

  describe "EmployeeScope over membership" do
    let(:manager) { user_with(%w[view_employees], scopes: { "view_employees" => "selected_branches" }) }

    before { manage_branch!(manager, branch_a) }

    def visible(user) = EmployeeScope.new(User.find(user.id)).for_permission(:view_employees)

    it "sees employees by regular and by temporary-coverage assignment to a selected branch" do
      regular  = user_with.tap { |u| assign(u, branch_a) }
      covering = user_with.tap { |u| assign(u, branch_b); cover(u, branch_a) }
      other    = user_with.tap { |u| assign(u, branch_b) }

      expect(visible(manager)).to contain_exactly(regular, covering)
      expect(visible(manager)).not_to include(other)
    end

    it "an employee assigned to several branches is visible from each selected branch" do
      both = user_with.tap { |u| assign(u, branch_a); assign(u, branch_b) }
      other_manager = user_with(%w[view_employees], scopes: { "view_employees" => "selected_branches" })
      manage_branch!(other_manager, branch_b)

      expect(visible(manager)).to include(both)
      expect(visible(other_manager)).to include(both)
    end

    it "includes inactive members (callers add .active themselves)" do
      inactive = user_with.tap { |u| assign(u, branch_a) }
      inactive.update_column(:active, false)
      expect(visible(manager)).to include(inactive)
    end

    it "never returns a user of another business, even one planted on a selected branch" do
      outsider = create(:user, business: create(:business))
      # A row written before ShiftAssignment's business guard (BUG-031): planted directly.
      create(:shift_assignment, user: outsider, branch: create(:branch, business: outsider.business),
                                shift: create(:shift, business: outsider.business), effective_from: 1.month.ago.to_date)
        .update_column(:branch_id, branch_a.id)

      expect(visible(manager)).not_to include(outsider)
      expect(EmployeeScope.new(owner).for_permission(:view_employees)).not_to include(outsider)
    end

    it "working in a branch gives nothing unless the scope is Current Shift Branch" do
      worker = user_with(%w[view_employees], scopes: { "view_employees" => "selected_branches" }).tap { |u| assign(u, branch_b) }
      colleague = user_with.tap { |u| assign(u, branch_b) }
      expect(visible(worker)).to be_empty

      worker.permission_role.update_column(:permission_scopes, { "view_employees" => "current_shift_branch" })
      expect(visible(worker)).to contain_exactly(colleague)
    end

    it "a user without a role reaches nobody — there is no hierarchy fallback" do
      no_role = user_with
      user_with.tap { |u| assign(u, branch_b) }
      expect(EmployeeScope.new(no_role).for_permissions(:view_employees, :manage_employees)).to be_empty
    end

    it "the owner reaches every other user of the business" do
      member = user_with.tap { |u| assign(u, branch_a) }
      expect(EmployeeScope.new(owner).for_permission(:view_employees)).to include(member, manager)
      expect(owner.scope_for(:view_employees)).to eq("all_branches")
    end
  end

  describe "ApplicationPolicy helpers" do
    let(:scope_host) do
      Class.new(ApplicationPolicy::Scope) do
        def resolve = scope
        public :filter_by_data_scope, :filter_by_branch_scope
      end
    end
    let(:policy_host) do
      Class.new(ApplicationPolicy) { public :branch_within_scope?, :branches_within_scope? }
    end

    let(:manager) do
      user_with(%w[view_employees view_expenses], scopes: { "view_expenses" => "selected_branches", "view_employees" => "selected_branches" })
    end
    let!(:member)  { user_with.tap { |u| assign(u, branch_a) } }
    let!(:outside) { user_with.tap { |u| assign(u, branch_b) } }

    before { manage_branch!(manager, branch_a) }

    def data(*permissions)
      scope_host.new(manager, User.where(business: business))
                .filter_by_data_scope(User.where(business: business), *permissions, user_id_column: :id)
    end

    it "filter_by_data_scope adds the viewer to the permission's reach; an unheld permission reaches only the viewer" do
      expect(data(:view_employees)).to contain_exactly(manager, member)
      expect(data(:view_payroll)).to contain_exactly(manager)
    end

    it "filter_by_data_scope keeps inactive members" do
      member.update_column(:active, false)
      expect(data(:view_employees)).to include(member)
    end

    it "refuses a scope value where permissions are expected" do
      %w[self branch business default all_branches].each do |value|
        expect { data(value) }.to raise_error(ArgumentError), value
      end
    end

    def branch_filtered(user)
      relation = Expense.where(business: business)
      scope_host.new(user, relation).filter_by_branch_scope(relation, :view_expenses)
    end

    def rescope!(value)
      role = manager.permission_role.reload
      role.update_column(:permission_scopes, role.permission_scopes.merge("view_expenses" => value))
      User.find(manager.id)
    end

    it "filter_by_branch_scope: selected branches + own; self → own only; all_branches → everything" do
      in_a  = create(:expense, business: business, branch: branch_a)
      in_b  = create(:expense, business: business, branch: branch_b)
      own_b = create(:expense, business: business, branch: branch_b, created_by: manager)

      expect(branch_filtered(manager)).to contain_exactly(in_a, own_b)
      expect(branch_filtered(rescope!("self"))).to contain_exactly(own_b)
      expect(branch_filtered(rescope!("all_branches"))).to contain_exactly(in_a, in_b, own_b)
    end

    it "branch_within_scope? / branches_within_scope? follow the first held permission's scope; nothing by default" do
      policy = policy_host.new(manager, Expense)

      expect(policy.branch_within_scope?(branch_a.id, :view_expenses)).to be(true)
      expect(policy.branch_within_scope?(branch_b.id, :view_expenses)).to be(false)
      expect(policy.branch_within_scope?(nil, :view_expenses)).to be(false)
      expect(policy.branch_within_scope?(nil, :view_expenses, allow_nil: true)).to be(true)
      expect(policy.branches_within_scope?([ branch_a.id ], :view_expenses)).to be(true)
      expect(policy.branches_within_scope?([ branch_a.id, branch_b.id ], :view_expenses)).to be(false)
      expect(policy.branches_within_scope?([], :view_expenses)).to be(false)
      expect(policy.branch_within_scope?(branch_a.id, :view_payroll)).to be(false) # unheld: no default
    end

    it "an owner passes every branch check, including empty and nil" do
      policy = policy_host.new(owner, Expense)

      expect(policy.branch_within_scope?(nil, :view_expenses)).to be(true)
      expect(policy.branches_within_scope?([], :view_expenses)).to be(true)
      expect(policy.branches_within_scope?([ branch_b.id ], :view_expenses)).to be(true)
    end

    it "Current Shift Branch lets the shift branch satisfy the write-scope check (laundry staff)" do
      worker = user_with(%w[view_towel_balances create_towel_transfers],
                         scopes: { "view_towel_balances" => "current_shift_branch", "create_towel_transfers" => "current_shift_branch" })
      assign(worker, branch_b)
      policy = policy_host.new(User.find(worker.id), Expense)
      expect(policy.branch_within_scope?(branch_b.id, :create_towel_transfers)).to be(true)
      expect(policy.branch_within_scope?(branch_a.id, :create_towel_transfers)).to be(false)
    end
  end
end
