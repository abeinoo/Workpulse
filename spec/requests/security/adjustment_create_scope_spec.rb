require "rails_helper"

# POST /adjustments (the standalone web form) creates an adjustment only for an
# employee inside the creator's manage_adjustments scope, or for the creator —
# the same rule as POST /api/v1/payroll_periods/:id/payroll_adjustments
# (PayrollAdjustmentPolicy#create?). A refused request writes nothing.
RSpec.describe "Adjustment create — employee scope", type: :request do
  let(:business) { create(:business) }
  let(:branch_a) { create(:branch, business: business) }
  let(:branch_b) { create(:branch, business: business) }
  let(:shift)    { create(:shift, :fixed_time, business: business) }
  let(:today)    { BusinessDay.current(context: business) }

  def member_of(branch, biz: business)
    create(:user, business: biz).tap do |user|
      create(:shift_assignment, user: user, branch: branch, shift: create(:shift, :fixed_time, business: biz),
                                effective_from: today - 30)
    end
  end

  let(:inside)  { member_of(branch_a) }
  let(:outside) { member_of(branch_b) }

  # Selected Branches = { branch_a } for manage_adjustments.
  let(:manager) do
    api_user_with(business, :view_adjustments, :manage_adjustments).tap { |user| manage_branch!(user, branch_a) }
  end

  def create_for(user)
    post "/adjustments", params: { payroll_adjustment: { adjustment_type: "cash_incentive", amount: "50",
                                                         reason: "Monthly target", user_id: user.id,
                                                         period_key: "#{today.year}-#{today.month}" } }
  end

  it "creates a pending adjustment for an employee inside the manage_adjustments scope" do
    sign_in manager

    expect { create_for(inside) }.to change(PayrollAdjustment, :count).by(1)
    expect(PayrollAdjustment.last).to have_attributes(user_id: inside.id, created_by_id: manager.id,
                                                      review_status: "pending_review")
  end

  it "refuses an employee of a branch outside the scope and writes nothing" do
    sign_in manager

    expect { create_for(outside) }.not_to change(PayrollAdjustment, :count)
    expect(response).to redirect_to(root_path)
  end

  it "refuses another employee with a self-only manage_adjustments scope" do
    self_only = api_user_with(business, :view_adjustments, :manage_adjustments,
                              scopes: { "view_adjustments" => "self", "manage_adjustments" => "self" })
    sign_in self_only

    expect { create_for(inside) }.not_to change(PayrollAdjustment, :count)
  end

  it "refuses a user without manage_adjustments" do
    sign_in api_user_with(business, :view_adjustments)

    expect { create_for(inside) }.not_to change(PayrollAdjustment, :count)
  end

  it "refuses an employee of another business" do
    sign_in manager

    foreign = create(:business)

    expect { create_for(member_of(create(:branch, business: foreign), biz: foreign)) }.not_to change(PayrollAdjustment, :count)
  end

  it "still lets the owner create for any employee of the business" do
    sign_in create(:user, :owner, business: business)

    expect { create_for(outside) }.to change(PayrollAdjustment, :count).by(1)
  end
end
