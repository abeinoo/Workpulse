require "rails_helper"

# Shifts::Assigner with an actor applies the actor's shift-assignment scope
# (Shifts::AssignmentScopeGuard) after the business checks, records the actor
# as created_by, and writes nothing when refused. Without an actor (system and
# console callers) only the business checks apply, as before.
RSpec.describe Shifts::Assigner, "actor scope" do
  let(:business) { create(:business) }
  let(:branch_a) { create(:branch, business: business) }
  let(:branch_b) { create(:branch, business: business) }
  let(:shift)    { create(:shift, :fixed_time, business: business) }
  let(:employee) { create(:user, business: business) }
  let(:today)    { BusinessDay.current(context: business) }
  let(:assigner) do
    user_with(business, :view_shifts, :assign_shifts).tap { |user| manage_branch!(user, branch_a) }
  end

  def user_with(biz, *permissions, scopes: {})
    role = inventory_role!(biz, permissions: permissions.map(&:to_s), permission_scopes: scopes)
    create(:user, business: biz, permission_role: role)
  end

  def call(branch:, actor:)
    described_class.call(business: business, actor: actor,
                         params: { user_id: employee.id, shift_id: shift.id, branch_id: branch.id, effective_from: today })
  end

  it "creates inside the actor's scope and records the actor" do
    result = call(branch: branch_a, actor: assigner)

    expect(result).to be_success
    expect(result.assignment.created_by).to eq(assigner)
  end

  it "refuses outside the actor's scope without closing the employee's open assignment" do
    open_one = create(:shift_assignment, user: employee, branch: branch_b, shift: shift,
                                         effective_from: today - 30, effective_to: nil)

    expect { call(branch: branch_b, actor: assigner) }.not_to change(ShiftAssignment, :count)
    expect(open_one.reload.effective_to).to be_nil
  end

  it "refuses an actor from another business" do
    outsider = user_with(create(:business), :view_shifts, :assign_shifts,
                        scopes: { "assign_shifts" => PermissionRole::ALL_BRANCHES })

    result = call(branch: branch_a, actor: outsider)

    expect(result).not_to be_success
    expect(result.error).to eq("Employee not found in this business")
  end

  it "keeps the business-only behaviour without an actor" do
    expect(call(branch: branch_b, actor: nil)).to be_success
  end
end
