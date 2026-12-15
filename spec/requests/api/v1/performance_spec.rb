require "rails_helper"

# /api/v1/performance_reviews and /api/v1/performance_observations (read).
RSpec.describe "API v1 — performance reviews and observations", type: :request do
  let(:business)   { create(:business, timezone: "UTC") }
  let!(:owner)     { create(:user, :owner, business: business) }
  let(:department) { create(:department, business: business) }
  let(:template)   { EvaluationTemplate.create!(business: business, department: department, name: "Template") }
  let(:criterion)  { EvaluationCriterion.create!(evaluation_template: template, name: "Punctuality", sort_order: 1) }
  let(:branch_a)   { create(:branch, business: business) }
  let(:branch_b)   { create(:branch, business: business) }
  let(:emp_a)      { create(:user, business: business, department: department, first_name: "Amal") }
  let(:emp_b)      { create(:user, business: business, department: department, first_name: "Badr") }

  before do
    create(:shift_assignment, user: emp_a, branch: branch_a, shift: create(:shift, :fixed_time, business: business))
    create(:shift_assignment, user: emp_b, branch: branch_b, shift: create(:shift, :fixed_time, business: business))
  end

  def review(employee:, status: "finalized", month: 5, score: 4)
    PerformanceReview.create!(
      business: business, employee: employee, reviewer: owner, department: department,
      review_year: 2026, review_month: month, status: status,
      finalized_at: (status == "finalized" ? Time.current : nil),
      performance_review_scores_attributes: [ { evaluation_criterion_id: criterion.id, score: score } ]
    )
  end

  def observation(employee:, type: "positive", date: Date.new(2026, 5, 10))
    PerformanceObservation.create!(business: business, evaluation_criterion: criterion, employee: employee,
                                   observed_by: owner, observation_date: date, observation_type: type, note: "Note")
  end

  describe "reviews" do
    let(:reviewer_all) do
      api_user_with(business, :view_monthly_reviews, scopes: { "view_monthly_reviews" => "all_branches" })
    end

    it "lists reviews in the caller's scope with filters, sorting and pagination" do
      r_a = review(employee: emp_a, month: 5, score: 5)
      r_b = review(employee: emp_b, month: 6, status: "draft", score: 2)
      sign_in reviewer_all

      get "/api/v1/performance_reviews", params: { page: 1, per_page: 10 }
      expect_standard_success
      expect(api_data.map { _1["id"] }).to eq([ r_b.id, r_a.id ])
      expect(api_data.last).to include("status" => "finalized", "average_score" => "5.0", "review_month" => 5,
                                       "employee" => { "id" => emp_a.id, "full_name" => emp_a.full_name })
      expect(response.parsed_body.dig("meta", "pagination", "total")).to eq(2)
    end

    it "applies filter[status]" do
      review(employee: emp_a)
      draft = review(employee: emp_b, status: "draft")
      sign_in reviewer_all
      get "/api/v1/performance_reviews", params: { filter: { status: "draft" } }
      expect(api_data.map { _1["id"] }).to eq([ draft.id ])
    end

    it "refuses an unknown filter with 400" do
      sign_in reviewer_all
      get "/api/v1/performance_reviews", params: { filter: { notes: "x" } }
      expect_standard_error(:bad_request, code: "bad_request")
    end

    it "limits a selected-branches reviewer to employees of their branches" do
      in_a = review(employee: emp_a)
      review(employee: emp_b)
      viewer = api_user_with(business, :view_monthly_reviews, scopes: { "view_monthly_reviews" => "selected_branches" })
      manage_branch!(viewer, branch_a)
      sign_in viewer

      get "/api/v1/performance_reviews"
      expect(api_data.map { _1["id"] }).to eq([ in_a.id ])
    end

    it "shows an employee only their own finalized reviews" do
      own_final = review(employee: emp_a)
      review(employee: emp_a, status: "draft", month: 6)
      review(employee: emp_b)
      sign_in emp_a

      get "/api/v1/performance_reviews"
      expect_standard_success
      expect(api_data.map { _1["id"] }).to eq([ own_final.id ])
    end

    it "returns a review with its criterion scores" do
      r = review(employee: emp_a, score: 3)
      sign_in emp_a
      get "/api/v1/performance_reviews/#{r.id}"
      expect_standard_success
      expect(api_data["scores"]).to eq([ { "criterion" => { "id" => criterion.id, "name" => "Punctuality" }, "score" => 3 } ])
    end

    it "is a 404 for the employee's own draft review" do
      draft = review(employee: emp_a, status: "draft")
      sign_in emp_a
      get "/api/v1/performance_reviews/#{draft.id}"
      expect_standard_error(:not_found, code: "not_found")
    end

    it "is a 404 for a review outside a branch-scoped reviewer's scope" do
      other = review(employee: emp_b)
      viewer = api_user_with(business, :view_monthly_reviews, scopes: { "view_monthly_reviews" => "selected_branches" })
      manage_branch!(viewer, branch_a)
      sign_in viewer
      get "/api/v1/performance_reviews/#{other.id}"
      expect_standard_error(:not_found, code: "not_found")
    end

    it "is a 404 for another business's review, even for the owner" do
      other_business = create(:business)
      foreign = create(:performance_review, business: other_business, status: "finalized")
      sign_in owner
      get "/api/v1/performance_reviews/#{foreign.id}"
      expect_standard_error(:not_found, code: "not_found")
    end
  end

  describe "observations" do
    let(:notes_viewer) { api_user_with(business, :view_notes, scopes: { "view_notes" => "all_branches" }) }

    it "lists observations with date and type filters" do
      positive = observation(employee: emp_a, date: Date.new(2026, 5, 10))
      observation(employee: emp_b, type: "negative", date: Date.new(2026, 5, 12))
      observation(employee: emp_a, date: Date.new(2026, 4, 1))
      sign_in notes_viewer

      get "/api/v1/performance_observations",
          params: { filter: { observation_type: "positive", observed_from: "2026-05-01", observed_to: "2026-05-31" } }
      expect_standard_success
      expect(api_data.map { _1["id"] }).to eq([ positive.id ])
      expect(api_data.first).to include("observation_type" => "positive", "observation_date" => "2026-05-10",
                                        "criterion" => { "id" => criterion.id, "name" => "Punctuality" },
                                        "observed_by" => { "id" => owner.id, "full_name" => owner.full_name })
    end

    it "limits a selected-branches viewer to employees of their branches" do
      in_a = observation(employee: emp_a)
      observation(employee: emp_b)
      viewer = api_user_with(business, :view_notes, scopes: { "view_notes" => "selected_branches" })
      manage_branch!(viewer, branch_a)
      sign_in viewer

      get "/api/v1/performance_observations"
      expect(api_data.map { _1["id"] }).to eq([ in_a.id ])
    end

    it "refuses the list with 403 to an employee without observation permissions" do
      observation(employee: emp_a)
      sign_in emp_a
      get "/api/v1/performance_observations"
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "shows an observation in scope" do
      obs = observation(employee: emp_a)
      sign_in notes_viewer
      get "/api/v1/performance_observations/#{obs.id}"
      expect_standard_success
      expect(api_data).to include("id" => obs.id, "note" => "Note")
    end

    it "is a 404 for an observation outside a branch-scoped viewer's scope" do
      other = observation(employee: emp_b)
      viewer = api_user_with(business, :view_notes, scopes: { "view_notes" => "selected_branches" })
      manage_branch!(viewer, branch_a)
      sign_in viewer
      get "/api/v1/performance_observations/#{other.id}"
      expect_standard_error(:not_found, code: "not_found")
    end

    it "is a 404 for another business's observation, even for the owner" do
      other      = create(:business)
      other_dept = create(:department, business: other)
      other_crit = EvaluationCriterion.create!(name: "C", evaluation_template:
                                                 EvaluationTemplate.create!(business: other, department: other_dept, name: "T"))
      other_emp  = create(:user, business: other, department: other_dept)
      foreign = PerformanceObservation.create!(business: other, evaluation_criterion: other_crit, employee: other_emp,
                                               observed_by: other_emp, observation_date: Date.current, observation_type: "neutral")
      sign_in owner
      get "/api/v1/performance_observations/#{foreign.id}"
      expect_standard_error(:not_found, code: "not_found")
    end
  end
end
