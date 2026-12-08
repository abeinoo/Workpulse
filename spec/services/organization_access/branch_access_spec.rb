require "rails_helper"

# The single branch-access resolver (2026-12-06). Branch access comes ONLY
# from the permission's branch scope on the user's Permission Role:
#   self / current_shift_branch / selected_branches / all_branches,
# never from a management assignment, never from a default, and every
# missing, retired or unknown value fails closed.
RSpec.describe OrganizationAccess::BranchAccess do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr") }
  let!(:maadi)   { create(:branch, business: business, name: "Maadi") }
  let!(:foreign) { create(:branch, business: other, name: "Foreign") }

  def role_with(scopes)
    business.permission_roles.create!(name: "Role #{SecureRandom.hex(3)}", permissions: scopes.keys.map(&:to_s),
                                      permission_scopes: scopes.transform_keys(&:to_s))
  end

  def holder(role) = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }

  def select!(role, permission, *branches)
    branches.each do |b|
      PermissionRoleBranchScope.create!(business_id: business.id, permission_role_id: role.id, permission: permission.to_s, branch_id: b.id)
    end
  end

  def grant(user, *permissions) = described_class.for(User.find(user.id), *permissions)

  it "offers exactly the four scopes" do
    expect(PermissionRole::SCOPE_OPTIONS).to eq(%w[self current_shift_branch selected_branches all_branches])
  end

  describe "self (Personal Data Only)" do
    it "reaches no branch and no other employee" do
      user = holder(role_with(view_employees: "self"))
      g = grant(user, :view_employees)
      expect(g.all?).to be(false)
      expect(g.branch_ids).to eq([])
      colleague = create(:user, business: business)
      create(:shift_assignment, user: colleague, branch: shubra)
      create(:shift_assignment, user: user, branch: shubra)
      expect(EmployeeScope.new(user).for_permission(:view_employees)).to contain_exactly(user)
    end
  end

  describe "current_shift_branch" do
    let(:role) { role_with(view_employees: "current_shift_branch") }

    it "resolves the branch of the applicable shift on the current business day" do
      user = holder(role)
      create(:shift_assignment, user: user, branch: nasr, effective_from: 1.month.ago.to_date)
      expect(grant(user, :view_employees).branch_ids).to eq([ nasr.id ])
    end

    it "gives no branch without an applicable shift (never every branch)" do
      user = holder(role)
      expect(grant(user, :view_employees).branch_ids).to eq([])
      create(:shift_assignment, user: user, branch: nasr, effective_from: 2.months.ago.to_date, effective_to: 1.month.ago.to_date)
      expect(grant(user, :view_employees).branch_ids).to eq([])
    end

    it "gives no branch when the shift branch is inactive" do
      user = holder(role)
      create(:shift_assignment, user: user, branch: nasr, effective_from: 1.month.ago.to_date)
      nasr.update_column(:active, false)
      expect(grant(user, :view_employees).branch_ids).to eq([])
    end

    it "follows a change of the applicable shift" do
      user = holder(role)
      today = BusinessDay.current(context: business)
      create(:shift_assignment, user: user, branch: nasr, effective_from: today - 30, effective_to: today - 1)
      create(:shift_assignment, user: user, branch: maadi, effective_from: today)
      expect(grant(user, :view_employees).branch_ids).to eq([ maadi.id ])
    end

    it "uses the business day, not the calendar day" do
      user = holder(role)
      create(:shift_assignment, user: user, branch: nasr, effective_from: 1.month.ago.to_date)
      expect(BusinessDay).to receive(:current).with(context: business).at_least(:once).and_call_original
      grant(user, :view_employees)
    end

    it "reaches only the employees of that branch" do
      user = holder(role)
      create(:shift_assignment, user: user, branch: nasr, effective_from: 1.month.ago.to_date)
      at_nasr   = create(:user, business: business).tap { create(:shift_assignment, user: _1, branch: nasr) }
      at_shubra = create(:user, business: business).tap { create(:shift_assignment, user: _1, branch: shubra) }
      visible = EmployeeScope.new(user).for_permission(:view_employees)
      expect(visible).to include(at_nasr)
      expect(visible).not_to include(at_shubra)
    end
  end

  describe "selected_branches" do
    it "reaches exactly the listed branches" do
      role = role_with(view_expenses: "selected_branches")
      select!(role, :view_expenses, shubra, maadi)
      expect(grant(holder(role), :view_expenses).branch_ids).to contain_exactly(shubra.id, maadi.id)
    end

    it "an empty list is no branch — never unrestricted" do
      role = role_with(view_expenses: "selected_branches")
      g = grant(holder(role), :view_expenses)
      expect(g.all?).to be(false)
      expect(g.branch_ids).to eq([])
    end

    it "keeps an already-selected branch that was deactivated readable (its history)" do
      role = role_with(view_expenses: "selected_branches")
      select!(role, :view_expenses, shubra)
      shubra.update_column(:active, false)
      expect(grant(holder(role), :view_expenses).branch_ids).to eq([ shubra.id ])
    end

    it "can never store a branch of another business" do
      role = role_with(view_expenses: "selected_branches")
      expect {
        PermissionRoleBranchScope.insert_all!([ { business_id: business.id, permission_role_id: role.id, permission: "view_expenses",
                                                  branch_id: foreign.id, created_at: Time.current, updated_at: Time.current } ])
      }.to raise_error(ActiveRecord::InvalidForeignKey)
    end
  end

  describe "all_branches" do
    it "reaches every branch of the user's own business only" do
      user = holder(role_with(view_expenses: "all_branches"))
      g = grant(user, :view_expenses)
      expect(g.all?).to be(true)
      expect(described_class.branch_ids(User.find(user.id), :view_expenses)).to contain_exactly(shubra.id, nasr.id, maadi.id)
    end
  end

  describe "fail closed" do
    it "denies a missing, retired or unknown scope" do
      %w[branch area business business_wide galaxy].each do |legacy|
        role = role_with(view_employees: "self")
        role.update_column(:permission_scopes, { "view_employees" => legacy })
        expect(grant(holder(role), :view_employees).branch_ids).to eq([]), legacy
        expect(grant(holder(role), :view_employees).all?).to be(false), legacy
      end
      role = role_with(view_employees: "self")
      role.update_column(:permission_scopes, {})
      expect(grant(holder(role), :view_employees).branch_ids).to eq([])
    end

    it "denies without the permission or without a role" do
      expect(grant(holder(role_with(view_employees: "all_branches")), :view_expenses).branch_ids).to eq([])
      expect(grant(create(:user, business: business), :view_expenses).branch_ids).to eq([])
    end

    it "refuses a call without a permission, and pass-through of scope values to the policy helpers" do
      expect { described_class.for(create(:user, business: business)) }.to raise_error(ArgumentError)
      expect { ApplicationPolicy.assert_permissions!([ "business" ]) }.to raise_error(ArgumentError)
      expect { ApplicationPolicy.assert_permissions!([ :default ]) }.to raise_error(ArgumentError)
    end
  end

  describe "per permission" do
    it "resolves each permission with its own scope — different permissions, different branches" do
      role = role_with(view_employees: "current_shift_branch", view_attendance: "selected_branches", view_expenses: "all_branches",
                       view_payroll: "self")
      select!(role, :view_attendance, maadi)
      user = holder(role)
      create(:shift_assignment, user: user, branch: nasr, effective_from: 1.month.ago.to_date)

      expect(grant(user, :view_employees).branch_ids).to eq([ nasr.id ])
      expect(grant(user, :view_attendance).branch_ids).to eq([ maadi.id ])
      expect(grant(user, :view_expenses).all?).to be(true)
      expect(grant(user, :view_payroll).branch_ids).to eq([])
    end

    it "takes the first HELD scopable permission, never merging or borrowing a broader scope" do
      role = role_with(manage_attendance: "self", view_attendance: "self", view_employees: "all_branches")
      user = holder(role)
      expect(grant(user, :manage_attendance, :view_employees).branch_ids).to eq([])
      expect(grant(user, :manage_attendance, :view_employees).all?).to be(false)
    end

    it "skips a listed permission that cannot carry a branch scope" do
      role = business.permission_roles.create!(name: "Towels", permissions: %w[view_towel_balances adjust_towel_balances],
                                               permission_scopes: { "view_towel_balances" => "selected_branches" })
      select!(role, :view_towel_balances, shubra)
      expect(grant(holder(role), :adjust_towel_balances, :view_towel_balances).branch_ids).to eq([ shubra.id ])
    end
  end

  # Performance paths (2026-12-07): same decisions as .for, fewer queries.
  describe ".all_branches? and .grants" do
    def sql_touching(table, &block)
      statements = []
      callback = ->(*, payload) { statements << payload[:sql] if payload[:sql].include?(table) && !payload[:cached] }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record", &block)
      statements
    end

    let(:role) do
      role_with(view_employees: "current_shift_branch", view_attendance: "selected_branches", view_expenses: "all_branches",
                view_payroll: "self").tap { select!(_1, :view_attendance, shubra, maadi) }
    end
    let(:user) do
      holder(role).tap { create(:shift_assignment, user: _1, branch: nasr, effective_from: 1.month.ago.to_date) }
    end
    let(:permissions) { %i[view_employees view_attendance view_expenses view_payroll view_requests] }

    it "answers .all_branches? exactly as .for(...).all? — owner, every scope, retired values, no role, unheld" do
      owner = create(:user, business: business).tap { business.update!(owner: _1) }
      retired = holder(role_with(view_employees: "self")).tap { _1.permission_role.update_column(:permission_scopes, { "view_employees" => "business" }) }
      cases = [ [ User.find(user.id), permissions ], [ owner, [ :view_employees ] ], [ User.find(retired.id), [ :view_employees ] ],
                [ create(:user, business: business), [ :view_employees ] ] ]
      cases.each do |u, perms|
        perms.each do |perm|
          expect(described_class.all_branches?(u, perm)).to eq(described_class.for(u, perm).all?), "#{u.id} #{perm}"
        end
      end
    end

    it ".all_branches? never resolves a shift branch or a Selected Branches list" do
      u = User.find(user.id)
      expect(sql_touching("shift_assignments") { described_class.all_branches?(u, :view_employees) }).to be_empty
      expect(sql_touching("permission_role_branch_scopes") { described_class.all_branches?(u, :view_attendance) }).to be_empty
    end

    it ".grants gives each permission exactly the grant of .for(user, permission)" do
      u = User.find(user.id)
      batch = described_class.grants(u, permissions)
      permissions.each { |perm| expect(batch[perm.to_s]).to eq(described_class.for(u, perm)), perm }
    end

    it ".grants shares one Selected Branches query between permissions" do
      many = role_with(view_attendance: "selected_branches", view_employees: "selected_branches", view_expenses: "selected_branches")
      [ :view_attendance, :view_employees, :view_expenses ].each { select!(many, _1, shubra) }
      u = holder(many)
      expect(sql_touching("permission_role_branch_scopes") { described_class.grants(u, %i[view_attendance view_employees view_expenses]) }.size).to eq(1)
      expect(sql_touching("permission_role_branch_scopes") { %i[view_attendance view_employees view_expenses].each { described_class.for(u, _1) } }.size).to eq(3)
    end
  end

  describe "owner" do
    it "reaches every branch of the business, for any permission" do
      owner = create(:user, business: business).tap { business.update!(owner: _1) }
      expect(grant(owner, :view_expenses).all?).to be(true)
    end
  end
end
