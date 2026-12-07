require "rails_helper"

# EmployeeScope (2026-12-06): which OTHER employees a user reaches through a
# permission — decided only by that permission's branch scope on the user's
# role (OrganizationAccess::BranchAccess) and shift-driven branch membership.
# No management assignment, no hierarchy default.
RSpec.describe EmployeeScope, type: :service do
  let(:business)     { create(:business) }
  let!(:owner)       { create(:user, :owner, business: business) }
  let(:branch)       { create(:branch, business: business) }
  let(:other_branch) { create(:branch, business: business) }
  let(:shift)        { create(:shift, :fixed_time, business: business) }

  let!(:branch_emp)   { create(:user, business: business).tap { create(:shift_assignment, user: _1, branch: branch, shift: shift) } }
  let!(:other_emp)    { create(:user, business: business).tap { create(:shift_assignment, user: _1, branch: other_branch, shift: shift) } }
  let!(:floating_emp) { create(:user, business: business) } # no branch membership
  let!(:foreign_emp)  { create(:user) }

  def viewer(scope, permissions: %w[view_employees], branches: [])
    role = business.permission_roles.create!(name: "R #{SecureRandom.hex(3)}", permissions: permissions,
                                             permission_scopes: permissions.index_with { scope })
    branches.each { |b| PermissionRoleBranchScope.create!(business_id: business.id, permission_role_id: role.id, permission: permissions.first, branch_id: b.id) }
    create(:user, business: business, permission_role: role)
  end

  it "owner: every other user of the business, including branch-less ones" do
    result = described_class.new(owner).for_permission(:view_employees)
    expect(result).to include(branch_emp, other_emp, floating_emp)
    expect(result).not_to include(owner, foreign_emp)
  end

  it "all_branches: every other user of the business, never another business's" do
    v = viewer("all_branches")
    result = described_class.new(v).for_permission(:view_employees)
    expect(result).to include(branch_emp, other_emp, floating_emp)
    expect(result).not_to include(v, foreign_emp)
  end

  it "selected_branches: only employees currently assigned to the selected branches" do
    result = described_class.new(viewer("selected_branches", branches: [ branch ])).for_permission(:view_employees)
    expect(result).to contain_exactly(branch_emp)
  end

  it "selected_branches with an empty list: nobody" do
    expect(described_class.new(viewer("selected_branches")).for_permission(:view_employees)).to be_empty
  end

  it "current_shift_branch: the employees of the viewer's current shift branch only" do
    v = viewer("current_shift_branch")
    create(:shift_assignment, user: v, branch: other_branch, shift: shift)
    result = described_class.new(User.find(v.id)).for_permission(:view_employees)
    expect(result).to contain_exactly(other_emp)
  end

  it "current_shift_branch without an applicable shift: nobody" do
    expect(described_class.new(viewer("current_shift_branch")).for_permission(:view_employees)).to be_empty
  end

  it "self: only the viewer (Personal Data Only)" do
    v = viewer("self")
    expect(described_class.new(v).for_permission(:view_employees)).to contain_exactly(v)
  end

  it "a missing, retired or unknown scope: nobody" do
    v = viewer("self")
    %w[branch area business galaxy].each do |legacy|
      v.permission_role.update_column(:permission_scopes, { "view_employees" => legacy })
      expect(described_class.new(User.find(v.id)).for_permission(:view_employees)).to be_empty, legacy
    end
  end

  it "#for_permissions: the first held permission decides, with its own scope" do
    v = viewer("self", permissions: %w[view_attendance view_employees])
    v.permission_role.update_column(:permission_scopes, { "view_attendance" => "self", "view_employees" => "all_branches" })
    expect(described_class.new(User.find(v.id)).for_permissions(:view_attendance, :view_employees)).to contain_exactly(v)
    expect(described_class.new(User.find(v.id)).for_permissions(:view_employees, :view_attendance)).to include(branch_emp, other_emp)
  end

  it "#includes? checks one employee against the permission's scope" do
    v = viewer("selected_branches", branches: [ branch ])
    expect(described_class.new(v).includes?(branch_emp.id, :view_employees)).to be(true)
    expect(described_class.new(v).includes?(other_emp.id, :view_employees)).to be(false)
  end
end
