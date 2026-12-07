require "rails_helper"

# Payroll branch review without branch-manager assignments (2026-12-06):
# a slot opens for every branch with employees in the period, with no
# reviewer; who may complete it (or request changes) is decided at the moment
# of review by complete_branch_review + that permission's branch scope.
RSpec.describe "Payroll branch review — Permission Role scopes only" do
  let(:business) { create(:business) }
  let(:shift)    { create(:shift, :hour_based, business: business) }
  let(:shubra)   { create(:branch, business: business, name: "Shubra") }
  let(:nasr)     { create(:branch, business: business, name: "Nasr") }
  let(:owner)    { create(:user, business: business).tap { business.update!(owner: _1) } }
  let(:period)   { create(:payroll_period, business: business, period_year: 2026, period_month: 10) }

  def employee_at(branch)
    create(:user, business: business).tap do |u|
      create(:shift_assignment, user: u, shift: shift, branch: branch, effective_from: Date.new(2026, 1, 1))
      create(:payroll_entry, payroll_period: period, user: u)
    end
  end

  def reviewer(scope, *branches)
    role = business.permission_roles.create!(name: "Reviewer #{SecureRandom.hex(3)}", permissions: %w[view_payroll complete_branch_review],
                                             permission_scopes: { "view_payroll" => "self", "complete_branch_review" => scope })
    branches.each do |b|
      PermissionRoleBranchScope.create!(business_id: business.id, permission_role_id: role.id, permission: "complete_branch_review", branch_id: b.id)
    end
    create(:user, business: business, permission_role: role)
  end

  before do
    employee_at(shubra)
    employee_at(nasr)
    expect(Payroll::SubmitForReview.call(period: period, by: owner)).to be_success
  end

  it "opens a pending slot for every branch with employees, with no reviewer" do
    reviews = period.reload.payroll_period_branch_reviews.where.not(branch_id: nil)
    expect(reviews.map(&:branch_id)).to contain_exactly(shubra.id, nasr.id)
    expect(reviews.map(&:reviewer_id).uniq).to eq([ nil ])
    expect(reviews.map(&:status).uniq).to eq([ "pending" ])
  end

  it "lets a reviewer whose scope includes the branch complete it, and records them" do
    rev = reviewer("selected_branches", shubra)
    result = Payroll::BranchReviewCompleter.call(period: period.reload, branch: shubra, reviewer: rev)
    expect(result).to be_success
    expect(period.payroll_period_branch_reviews.find_by(branch: shubra)).to have_attributes(status: "completed", reviewer_id: rev.id)
  end

  it "refuses a reviewer whose scope does not include the branch, or who lacks the permission" do
    rev = reviewer("selected_branches", shubra)
    expect(Payroll::BranchReviewCompleter.call(period: period.reload, branch: nasr, reviewer: rev)).not_to be_success
    expect(Payroll::ChangesRequester.call(period: period, branch: nasr, reviewer: rev, comment: "x")).not_to be_success
    plain = create(:user, business: business)
    expect(Payroll::BranchReviewCompleter.call(period: period, branch: shubra, reviewer: plain)).not_to be_success
    expect(period.payroll_period_branch_reviews.where(status: "pending").count).to eq(2)
  end

  it "refuses an empty Selected Branches list and a reviewer without a current shift branch" do
    expect(Payroll::BranchReviewCompleter.call(period: period.reload, branch: shubra, reviewer: reviewer("selected_branches"))).not_to be_success
    expect(Payroll::BranchReviewCompleter.call(period: period, branch: shubra, reviewer: reviewer("current_shift_branch"))).not_to be_success
  end

  it "checks the scope at the moment of review (a later narrowing applies)" do
    rev = reviewer("selected_branches", shubra)
    PermissionRoleBranchScope.where(permission_role_id: rev.permission_role_id).delete_all
    expect(Payroll::BranchReviewCompleter.call(period: period.reload, branch: shubra, reviewer: User.find(rev.id))).not_to be_success
  end

  it "advances the period once every branch slot is completed by authorized reviewers" do
    rev = reviewer("all_branches")
    [ shubra, nasr ].each { |b| expect(Payroll::BranchReviewCompleter.call(period: period.reload, branch: b, reviewer: rev)).to be_success }
    expect(period.reload).to be_branch_review_completed
  end

  it "resubmission returns changed slots to pending with no reviewer, keeping the history in the payroll audit log" do
    rev = reviewer("selected_branches", shubra)
    expect(Payroll::ChangesRequester.call(period: period.reload, branch: shubra, reviewer: rev, comment: "fix OT")).to be_success
    expect(Payroll::SubmitForReview.call(period: period.reload, by: owner)).to be_success
    expect(period.payroll_period_branch_reviews.find_by(branch: shubra)).to have_attributes(status: "pending", reviewer_id: nil)
    expect(PayrollAuditLog.where(payroll_period: period, action_type: "branch_changes_requested", actor_id: rev.id)).to exist
  end

  it "keeps the central review for All Branches reviewers only" do
    expect(PayrollPeriodBranchReview.central_reviewer?(reviewer("all_branches"))).to be(true)
    expect(PayrollPeriodBranchReview.central_reviewer?(reviewer("selected_branches", shubra, nasr))).to be(false)
  end

  it "preserves the reviewer of an existing (historical) slot" do
    historic = create(:user, business: business)
    slot = period.payroll_period_branch_reviews.find_by(branch: shubra)
    slot.update_columns(reviewer_id: historic.id, status: "completed", completed_at: 1.day.ago)
    expect(slot.reload).to be_valid
    expect(slot.reviewer_id).to eq(historic.id)
  end
end
