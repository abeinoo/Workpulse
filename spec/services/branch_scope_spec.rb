require "rails_helper"

# BranchScope is a thin reader over OrganizationAccess::BranchAccess
# (2026-12-06): the permission's branch scope on the user's role decides;
# management assignments no longer exist. The scope rules themselves are
# specified in spec/services/organization_access/branch_access_spec.rb.
RSpec.describe BranchScope, type: :service do
  let(:business)     { create(:business) }
  let(:owner)        { create(:user, :owner, business: business) }
  let!(:branch)      { create(:branch, business: business) }
  let!(:other_branch) { create(:branch, business: business) }
  let!(:foreign)     { create(:branch) }

  def holder(scope, branches: [])
    role = business.permission_roles.create!(name: "R #{SecureRandom.hex(3)}", permissions: %w[view_expenses],
                                             permission_scopes: { "view_expenses" => scope })
    branches.each { |b| PermissionRoleBranchScope.create!(business_id: business.id, permission_role_id: role.id, permission: "view_expenses", branch_id: b.id) }
    create(:user, business: business, permission_role: role)
  end

  it "lists the selected branches" do
    expect(described_class.new(holder("selected_branches", branches: [ branch ])).for_permission(:view_expenses)).to eq([ branch.id ])
  end

  it "expands all_branches (and the owner) to every branch of the business, never another business's" do
    expect(described_class.new(holder("all_branches")).for_permissions(:view_expenses)).to contain_exactly(branch.id, other_branch.id)
    expect(described_class.new(owner).for_permission(:view_expenses)).to contain_exactly(branch.id, other_branch.id)
  end

  it "resolves the current shift branch, and nothing without a shift" do
    user = holder("current_shift_branch")
    expect(described_class.new(user).for_permission(:view_expenses)).to eq([])
    create(:shift_assignment, user: user, branch: other_branch, effective_from: 1.week.ago.to_date)
    expect(described_class.new(User.find(user.id)).for_permission(:view_expenses)).to eq([ other_branch.id ])
  end

  it "gives no branch for self, for an unheld permission, or for a retired value" do
    expect(described_class.new(holder("self")).for_permission(:view_expenses)).to eq([])
    expect(described_class.new(holder("all_branches")).for_permission(:view_employee_balances)).to eq([])
    retired = holder("self").tap { |u| u.permission_role.update_column(:permission_scopes, { "view_expenses" => "business" }) }
    expect(described_class.new(User.find(retired.id)).grant(:view_expenses).all?).to be(false)
  end

  it "ignores shift membership unless the scope is Current Shift Branch" do
    user = holder("selected_branches")
    create(:shift_assignment, user: user, branch: branch, effective_from: 1.week.ago.to_date)
    expect(described_class.new(User.find(user.id)).for_permission(:view_expenses)).to eq([])
  end
end
