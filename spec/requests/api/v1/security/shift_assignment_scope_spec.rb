require "rails_helper"

# POST /api/v1/shift_assignments enforces the assigner's own shift-assignment
# scope, the same rules as the web form (Shifts::AssignmentScopeGuard): the
# branch must be inside the assign_shifts branch grant, and the employee must be
# available for a new assignment. A refused request writes nothing: no
# assignment is created and no existing assignment is closed.
RSpec.describe "API v1 — shift assignment scope", type: :request do
  let(:business)   { create(:business) }
  let(:branch_a)   { create(:branch, business: business) }
  let(:branch_b)   { create(:branch, business: business) }
  let(:shift)      { create(:shift, :fixed_time, business: business) }
  let(:employee)   { create(:user, business: business) }
  let(:today)      { BusinessDay.current(context: business) }

  # Selected Branches = { branch_a }.
  let(:branch_a_assigner) do
    api_user_with(business, :view_shifts, :assign_shifts).tap { |user| manage_branch!(user, branch_a) }
  end

  def assign(user_id: employee.id, branch_id: branch_a.id, extra: {})
    post "/api/v1/shift_assignments",
         params: { shift_assignment: { user_id: user_id, shift_id: shift.id, branch_id: branch_id,
                                       effective_from: today }.merge(extra) },
         as: :json
  end

  def message(key, **options) = ShiftAssignment.new.errors.tap { |e| e.add(:base, key, **options) }.full_messages.first

  describe "an assigner scoped to selected branches" do
    before { sign_in branch_a_assigner }

    it "assigns an available employee to a branch in scope and records the assigner" do
      expect { assign }.to change(ShiftAssignment, :count).by(1)

      expect_legacy_success(:created)
      created = ShiftAssignment.find(api_data["id"])
      expect(created).to have_attributes(user_id: employee.id, branch_id: branch_a.id, created_by_id: branch_a_assigner.id)
      expect(created).to be_regular
    end

    it "refuses a branch outside the scope and creates nothing" do
      expect { assign(branch_id: branch_b.id) }.not_to change(ShiftAssignment, :count)

      expect_legacy_error(:unprocessable_content, message: message(:branch_not_in_scope))
    end

    it "refuses an employee still assigned at another branch and leaves that assignment untouched" do
      elsewhere = create(:shift_assignment, user: employee, branch: branch_b, shift: shift,
                                            effective_from: today - 30, effective_to: nil)

      expect { assign }.not_to change(ShiftAssignment, :count)

      expect_legacy_error(:unprocessable_content,
                          message: message(:employee_not_available_for_assignment, count: ShiftAssignment::AVAILABILITY_WINDOW_DAYS))
      expect(elsewhere.reload.effective_to).to be_nil
    end

    it "refuses an employee with an open assignment at the same branch without closing it" do
      current = create(:shift_assignment, user: employee, branch: branch_a, shift: shift,
                                          effective_from: today - 30, effective_to: nil)

      expect { assign }.not_to change(ShiftAssignment, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(current.reload.effective_to).to be_nil
    end

    it "accepts an employee whose assignment elsewhere ends within the availability window" do
      create(:shift_assignment, user: employee, branch: branch_b, shift: shift,
                                effective_from: today - 30, effective_to: today + 2)

      expect { assign(extra: { effective_from: today + 3 }) }.to change(ShiftAssignment, :count).by(1)
      expect_legacy_success(:created)
    end

    it "cannot assign themselves" do
      expect { assign(user_id: branch_a_assigner.id) }.not_to change(ShiftAssignment, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "cannot create a floating assignment: assignment_kind is not accepted from the API" do
      assign(extra: { assignment_kind: "floating" })

      expect_legacy_success(:created)
      expect(ShiftAssignment.find(api_data["id"])).to be_regular
    end
  end

  describe "assigners whose scope reaches no branch" do
    it "refuses a role with assign_shifts but no configured scope" do
      sign_in api_user_with(business, :view_shifts, :assign_shifts)

      expect { assign }.not_to change(ShiftAssignment, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "refuses a self-scoped assigner" do
      sign_in api_user_with(business, :view_shifts, :assign_shifts,
                            scopes: { "assign_shifts" => PermissionRole::SELF_SCOPE, "view_shifts" => PermissionRole::SELF_SCOPE })

      expect { assign }.not_to change(ShiftAssignment, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "assigners whose scope reaches every branch" do
    it "lets an All Branches assigner assign to any branch" do
      sign_in api_user_with(business, :view_shifts, :assign_shifts,
                            scopes: { "assign_shifts" => PermissionRole::ALL_BRANCHES,
                                      "view_shifts"   => PermissionRole::ALL_BRANCHES })

      expect { assign(branch_id: branch_b.id) }.to change(ShiftAssignment, :count).by(1)
      expect_legacy_success(:created)
    end

    it "keeps the owner's authority over every branch" do
      owner = create(:user, :owner, business: business)
      sign_in owner

      expect { assign(branch_id: branch_b.id) }.to change(ShiftAssignment, :count).by(1)
      expect(ShiftAssignment.find(api_data["id"]).created_by_id).to eq(owner.id)
    end
  end

  describe "business isolation" do
    it "answers a foreign employee with the generic not-found message before any scope rule" do
      sign_in branch_a_assigner
      foreign = create(:user, business: create(:business))

      expect { assign(user_id: foreign.id) }.not_to change(ShiftAssignment, :count)
      expect_legacy_error(:unprocessable_content, message: "Employee not found in this business")
    end
  end
end
