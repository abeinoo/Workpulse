require "rails_helper"

# /api/v1/performance_observations writes + criteria, and the web Observations
# form (both through Performance::ObservationSaver / ObservationRemover).
RSpec.describe "Performance observation writes (API + web)", type: :request do
  let(:business)   { create(:business, timezone: "UTC") }
  let!(:owner)     { create(:user, :owner, business: business) }
  let(:department) { create(:department, business: business, name: "Kitchen") }
  let(:template)   { EvaluationTemplate.create!(business: business, department: department, name: "Template", active: true) }
  let!(:criterion) { EvaluationCriterion.create!(evaluation_template: template, name: "Punctuality", sort_order: 1) }
  let(:branch_a)   { create(:branch, business: business) }
  let(:branch_b)   { create(:branch, business: business) }
  let(:emp_a)      { create(:user, business: business, department: department) }
  let(:emp_b)      { create(:user, business: business, department: department) }
  let(:observer) do
    user = api_user_with(business, :view_notes, :create_observations,
                         scopes: { "view_notes" => "selected_branches", "create_observations" => "selected_branches" })
    manage_branch!(user, branch_a)
    user
  end

  before do
    create(:shift_assignment, user: emp_a, branch: branch_a, shift: create(:shift, :fixed_time, business: business))
    create(:shift_assignment, user: emp_b, branch: branch_b, shift: create(:shift, :fixed_time, business: business))
  end

  def attrs(employee: emp_a, **over)
    { employee_id: employee.id, evaluation_criterion_id: criterion.id, observation_date: "2026-05-10",
      observation_type: "positive", note: "On time all week" }.merge(over)
  end

  def observation_by(user, employee: emp_a)
    PerformanceObservation.create!(business: business, evaluation_criterion: criterion, employee: employee, observed_by: user,
                                   observation_date: Date.new(2026, 5, 1), observation_type: "neutral", note: "Original")
  end

  describe "API" do
    it "records an audited observation for an employee in scope" do
      sign_in observer
      post "/api/v1/performance_observations", params: { performance_observation: attrs }, as: :json
      expect_standard_success(:created)
      expect(api_data).to include("observation_type" => "positive", "note" => "On time all week",
                                  "observed_by" => { "id" => observer.id, "full_name" => observer.full_name })
      created = PerformanceObservation.find(api_data["id"])
      expect(AuditLog.where(auditable: created, action: "performance_observation_created")).to exist
    end

    it "refuses an employee outside the observer's scope with 422 and saves nothing" do
      sign_in observer
      expect {
        post "/api/v1/performance_observations", params: { performance_observation: attrs(employee: emp_b) }, as: :json
      }.not_to change(PerformanceObservation, :count)
      expect_standard_error(:unprocessable_content, code: "validation_failed")
    end

    it "refuses another business's employee with 422" do
      foreign = create(:user, business: create(:business))
      sign_in owner
      post "/api/v1/performance_observations", params: { performance_observation: attrs(employee: foreign) }, as: :json
      expect_standard_error(:unprocessable_content, code: "validation_failed")
    end

    it "refuses a viewer without create_observations with 403" do
      viewer = api_user_with(business, :view_notes, scopes: { "view_notes" => "all_branches" })
      sign_in viewer
      post "/api/v1/performance_observations", params: { performance_observation: attrs }, as: :json
      expect_standard_error(:forbidden, code: "forbidden")
    end

    it "lets the author revise an observation and audits the previous values" do
      obs = observation_by(observer)
      sign_in observer
      patch "/api/v1/performance_observations/#{obs.id}", params: { performance_observation: { note: "Revised" } }, as: :json
      expect_standard_success
      expect(obs.reload.note).to eq("Revised")
      entry = AuditLog.find_by!(auditable: obs, action: "performance_observation_updated")
      expect(entry.changes_json.to_s).to include("Original").and include("Revised")
    end

    it "refuses a revision by someone other than the author with 403" do
      obs = observation_by(owner)
      sign_in observer
      patch "/api/v1/performance_observations/#{obs.id}", params: { performance_observation: { note: "X" } }, as: :json
      expect_standard_error(:forbidden, code: "forbidden")
      expect(obs.reload.note).to eq("Original")
    end

    it "deletes the author's observation and keeps a snapshot in the audit log" do
      obs = observation_by(observer)
      sign_in observer
      delete "/api/v1/performance_observations/#{obs.id}", as: :json
      expect_standard_success
      expect(PerformanceObservation.exists?(obs.id)).to be(false)
      entry = AuditLog.find_by!(auditable_type: "PerformanceObservation", auditable_id: obs.id, action: "performance_observation_deleted")
      expect(entry.metadata.dig("snapshot", "note")).to eq("Original")
    end

    it "lists the criteria for an employee in scope and 404s outside it" do
      sign_in observer
      get "/api/v1/performance_observations/criteria", params: { employee_id: emp_a.id }
      expect_standard_success
      expect(api_data).to eq("employee_id" => emp_a.id, "department" => { "id" => department.id, "name" => "Kitchen" },
                             "criteria" => [ { "id" => criterion.id, "name" => "Punctuality" } ])
    end

    it "404s the criteria of an employee outside the scope" do
      sign_in observer
      get "/api/v1/performance_observations/criteria", params: { employee_id: emp_b.id }
      expect_standard_error(:not_found, code: "not_found")
    end
  end

  describe "web form" do
    it "records an observation through the service (audited)" do
      sign_in observer
      post performance_observations_path, params: { performance_observation: attrs }
      expect(response).to redirect_to(performance_observations_path)
      expect(AuditLog.where(auditable: PerformanceObservation.last, action: "performance_observation_created")).to exist
    end

    it "refuses an employee outside the observer's scope (crafted employee_id)" do
      sign_in observer
      expect {
        post performance_observations_path, params: { performance_observation: attrs(employee: emp_b) }
      }.not_to change(PerformanceObservation, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe Performance::ObservationSaver do
    it "lets the author revise the note after the employee left the observer's scope" do
      obs = observation_by(observer, employee: emp_b)
      result = described_class.new(actor: observer, observation_id: obs.id, attributes: { note: "Revised" }).call
      expect(result).to be_ok
      expect(obs.reload.note).to eq("Revised")
    end

    it "refuses moving an observation to an employee outside the scope" do
      obs = observation_by(observer)
      result = described_class.new(actor: observer, observation_id: obs.id, attributes: { employee_id: emp_b.id }).call
      expect(result).not_to be_ok
      expect(obs.reload.employee_id).to eq(emp_a.id)
    end
  end
end
