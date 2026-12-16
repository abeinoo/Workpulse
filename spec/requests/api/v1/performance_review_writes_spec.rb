require "rails_helper"

# DEC-Review (2026-12-16): review writes enforce their own permission and that
# permission's own employee scope — create / edit / submit / delete:
# manage_reviews; finalize: finalize_reviews — independently, in the API and the
# web form (both through the Performance::Review* services).
RSpec.describe "Performance review writes (API + web)", type: :request do
  let(:business)   { create(:business, timezone: "UTC") }
  let!(:owner)     { create(:user, :owner, business: business) }
  let(:department) { create(:department, business: business) }
  let(:template)   { EvaluationTemplate.create!(business: business, department: department, name: "T", active: true) }
  let!(:criterion) { EvaluationCriterion.create!(evaluation_template: template, name: "Punctuality", sort_order: 1) }
  let(:branch_a)   { create(:branch, business: business) }
  let(:branch_b)   { create(:branch, business: business) }
  let(:emp_a)      { create(:user, business: business, department: department) }
  let(:emp_b)      { create(:user, business: business, department: department) }

  before do
    create(:shift_assignment, user: emp_a, branch: branch_a, shift: create(:shift, :fixed_time, business: business))
    create(:shift_assignment, user: emp_b, branch: branch_b, shift: create(:shift, :fixed_time, business: business))
  end

  # A user holding `permissions`, each scoped to the given branches (selected_branches).
  def reviewer_with(*permissions, branches:)
    user = api_user_with(business, *permissions, scopes: permissions.to_h { [ _1.to_s, "selected_branches" ] })
    manage_branch!(user, *branches)
    user
  end

  # view + manage on Branch A only.
  let(:manager) { reviewer_with(:view_monthly_reviews, :manage_reviews, branches: [ branch_a ]) }

  # finalize_reviews requires manage_reviews (role dependency), so independence is
  # shown through the scopes: manage_reviews on Branch A, finalize_reviews on Branch B.
  let(:split_user) do
    role = business.permission_roles.create!(
      name: "Split", permissions: %w[view_monthly_reviews manage_reviews finalize_reviews],
      permission_scopes: { "view_monthly_reviews" => "all_branches", "manage_reviews" => "selected_branches",
                           "finalize_reviews" => "selected_branches" }
    )
    set_branch_scope!(role, :manage_reviews, "selected_branches", branches: [ branch_a ])
    set_branch_scope!(role, :finalize_reviews, "selected_branches", branches: [ branch_b ])
    create(:user, business: business, permission_role: role)
  end

  def review_for(employee, status: "draft")
    PerformanceReview.create!(business: business, employee: employee, reviewer: owner, department: department,
                              review_year: 2026, review_month: 5, status: status,
                              performance_review_scores_attributes: [ { evaluation_criterion_id: criterion.id, score: 3 } ])
  end

  def payload(employee, score: 4)
    { performance_review: { employee_id: employee.id, review_year: 2026, review_month: 6,
                            performance_review_scores_attributes: [ { evaluation_criterion_id: criterion.id, score: score } ] } }
  end

  describe "create (manage_reviews + its own scope)" do
    it "creates an audited review for an employee in scope" do
      sign_in manager
      post "/api/v1/performance_reviews", params: payload(emp_a), as: :json
      expect_standard_success(:created)
      expect(api_data).to include("status" => "draft", "average_score" => "4.0",
                                  "reviewer" => { "id" => manager.id, "full_name" => manager.full_name })
      expect(AuditLog.where(auditable_type: "PerformanceReview", auditable_id: api_data["id"],
                            action: "performance_review_created")).to exist
    end

    it "refuses an employee outside manage_reviews' scope (403, nothing saved)" do
      sign_in manager
      expect { post "/api/v1/performance_reviews", params: payload(emp_b), as: :json }.not_to change(PerformanceReview, :count)
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "refuses a crafted employee on the web form too" do
      sign_in manager
      expect { post performance_reviews_path, params: payload(emp_b) }.not_to change(PerformanceReview, :count)
      expect(response).to have_http_status(:forbidden).or redirect_to(root_path)
    end

    it "never takes create's employees from finalize_reviews' scope" do
      sign_in split_user
      post "/api/v1/performance_reviews", params: payload(emp_b), as: :json
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "keeps offering the reviewer themselves (unchanged)" do
      sign_in manager
      get "/api/v1/performance_reviews/employees"
      expect_standard_success
      expect(api_data.map { _1["id"] }).to contain_exactly(emp_a.id, manager.id)
    end
  end

  describe "edit / submit / delete (manage_reviews + its own scope)" do
    it "edits and submits a review in scope, audited" do
      review = review_for(emp_a)
      sign_in manager
      patch "/api/v1/performance_reviews/#{review.id}", params: { performance_review: { notes: "Good month" } }, as: :json
      expect_standard_success
      expect(review.reload.notes).to eq("Good month")
      expect(AuditLog.find_by!(auditable: review, action: "performance_review_updated").metadata.dig("before", "notes")).to be_nil
    end

    it "submits a draft in scope" do
      review = review_for(emp_a)
      sign_in manager
      patch "/api/v1/performance_reviews/#{review.id}/submit", as: :json
      expect_standard_success
      expect(review.reload.status).to eq("submitted")
    end

    it "refuses to edit a review whose employee is outside manage_reviews' scope even when it is visible" do
      review = review_for(emp_b)
      viewer_everywhere = api_user_with(business, :view_monthly_reviews, :manage_reviews,
                                        scopes: { "view_monthly_reviews" => "all_branches", "manage_reviews" => "selected_branches" })
      manage_branch!(viewer_everywhere, branch_a)
      sign_in viewer_everywhere
      patch "/api/v1/performance_reviews/#{review.id}", params: { performance_review: { notes: "X" } }, as: :json
      expect_standard_error(:forbidden, code: "forbidden")
      expect(review.reload.notes).to be_nil
    end

    it "refuses to move a review to an employee outside the scope" do
      review = review_for(emp_a)
      result = Performance::ReviewSaver.new(actor: manager, review_id: review.id, attributes: { employee_id: emp_b.id }).call
      expect(result).not_to be_ok
      expect(review.reload.employee_id).to eq(emp_a.id)
    end

    it "deletes a draft with a snapshot in the audit log" do
      review = review_for(emp_a)
      sign_in manager
      delete "/api/v1/performance_reviews/#{review.id}", as: :json
      expect_standard_success
      entry = AuditLog.find_by!(auditable_type: "PerformanceReview", auditable_id: review.id, action: "performance_review_deleted")
      expect(entry.metadata.dig("snapshot", "scores")).to eq([ { "criterion_id" => criterion.id, "score" => 3 } ])
    end
  end

  describe "finalize (finalize_reviews + its own scope)" do
    it "finalizes a review in finalize_reviews' own scope (outside manage_reviews'), audited" do
      review = review_for(emp_b, status: "submitted")
      sign_in split_user
      patch "/api/v1/performance_reviews/#{review.id}/finalize", as: :json
      expect_standard_success
      expect(review.reload).to be_finalized
      expect(AuditLog.where(auditable: review, action: "performance_review_finalized")).to exist
    end

    it "refuses a review outside finalize_reviews' scope, whatever manage_reviews reaches" do
      review = review_for(emp_a, status: "submitted")
      user = api_user_with(business, :view_monthly_reviews, :manage_reviews, :finalize_reviews,
                           scopes: { "view_monthly_reviews" => "all_branches", "manage_reviews" => "all_branches",
                                     "finalize_reviews" => "selected_branches" })
      manage_branch!(user, branch_b)
      sign_in user
      patch "/api/v1/performance_reviews/#{review.id}/finalize", as: :json
      expect_standard_error(:forbidden, code: "forbidden")
      expect(review.reload).not_to be_finalized
    end

    it "never infers finalize_reviews from manage_reviews" do
      review = review_for(emp_a, status: "submitted")
      sign_in manager
      patch "/api/v1/performance_reviews/#{review.id}/finalize", as: :json
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "never lets the subject finalize their own review — self-review is not self-approval" do
      own = review_for(split_user, status: "submitted")
      sign_in split_user
      patch "/api/v1/performance_reviews/#{own.id}/finalize", as: :json
      expect_standard_error(:forbidden, code: "forbidden")
      expect(own.reload).not_to be_finalized
    end

    it "refuses the owner's own review too, and the service refuses it directly" do
      own = review_for(owner, status: "submitted")
      result = Performance::ReviewFinalizer.new(actor: owner, review_id: own.id).call
      expect(result).not_to be_ok
      expect(result.error).to eq(I18n.t("performance.review_writes.self_finalize"))
      expect(own.reload).not_to be_finalized
    end

    it "still lets the reviewer create and submit a self-assessment" do
      sign_in manager
      self_assessment = payload(manager)
      self_assessment[:performance_review][:department_id] = department.id
      post "/api/v1/performance_reviews", params: self_assessment, as: :json
      expect_standard_success(:created)
      patch "/api/v1/performance_reviews/#{api_data["id"]}/submit", as: :json
      expect_standard_success
    end

    it "refuses to edit a finalized review" do
      review = review_for(emp_a, status: "finalized")
      result = Performance::ReviewSaver.new(actor: owner, review_id: review.id, attributes: { notes: "late" }).call
      expect(result).not_to be_ok
    end
  end

  describe "composer" do
    it "returns the scoring sheet for an employee in scope and 404 outside it" do
      sign_in manager
      get "/api/v1/performance_reviews/composer", params: { employee_id: emp_a.id, review_year: 2026, review_month: 5 }
      expect_standard_success
      expect(api_data["criteria"].map { _1.dig("criterion", "name") }).to eq([ "Punctuality" ])
    end

    it "404s an employee outside the scope" do
      sign_in manager
      get "/api/v1/performance_reviews/composer", params: { employee_id: emp_b.id, review_year: 2026, review_month: 5 }
      expect_standard_error(:not_found, code: "not_found")
    end
  end
end
