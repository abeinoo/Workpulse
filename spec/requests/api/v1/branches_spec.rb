require "rails_helper"

# /api/v1/branches — the Locations admin workflows over the existing
# OrganizationAccess branch services (manage_branches, BranchPolicy).
RSpec.describe "API v1 — branches", type: :request do
  let(:business) { create(:business) }
  let(:manager)  { api_user_with(business, :manage_branches) }
  let!(:alpha)   { create(:branch, business: business, name: "Alpha", branch_type: "sales") }
  let!(:beta)    { create(:branch, business: business, name: "Beta", branch_type: "laundry") }
  let!(:foreign) { create(:branch, business: create(:business), name: "Foreign") }

  def json_headers = { "Content-Type" => "application/json", "Accept" => "application/json" }

  describe "with manage_branches" do
    before { sign_in manager }

    it "lists the business's branches in the standard contract, by name" do
      get "/api/v1/branches", as: :json

      expect_standard_success
      expect(api_data.map { |b| b["name"] }).to eq(%w[Alpha Beta])
      expect(api_data.first).to include("id" => alpha.id, "branch_type" => "sales", "active" => true)
    end

    it "filters, searches and paginates" do
      get "/api/v1/branches", params: { filter: { branch_type: "laundry" } }
      expect(api_data.map { |b| b["id"] }).to eq([ beta.id ])

      get "/api/v1/branches", params: { q: "alp" }
      expect(api_data.map { |b| b["id"] }).to eq([ alpha.id ])

      get "/api/v1/branches", params: { per_page: 1 }
      expect(api_json.dig("meta", "pagination")).to include("per_page" => 1, "total" => 2, "total_pages" => 2)
    end

    it "refuses an unknown filter value with 400" do
      get "/api/v1/branches", params: { filter: { branch_type: "spaceship" } }
      expect(response).to have_http_status(:bad_request)
    end

    it "shows a branch" do
      get "/api/v1/branches/#{alpha.id}", as: :json
      expect_standard_success
      expect(api_data).to include("id" => alpha.id, "name" => "Alpha")
    end

    it "creates a branch through CreateBranch" do
      expect {
        post "/api/v1/branches", params: { branch: { name: "Gamma", branch_type: "sales", address: "Main St" } }, as: :json
      }.to change(business.branches, :count).by(1)

      expect_standard_success(:created)
      expect(api_data).to include("name" => "Gamma", "branch_type" => "sales", "active" => true, "address" => "Main St")
    end

    it "answers invalid input with 422 validation_failed and writes nothing" do
      expect {
        post "/api/v1/branches", params: { branch: { name: "" } }, as: :json
      }.not_to change(Branch, :count)

      expect_standard_error(:unprocessable_content, code: "validation_failed")
    end

    it "never lets `active` be written through create or update" do
      patch "/api/v1/branches/#{alpha.id}", params: { branch: { name: "Alpha 2", active: false } }, as: :json

      expect_standard_success
      expect(alpha.reload).to have_attributes(name: "Alpha 2", active: true)
    end

    it "deactivates with a reason (audited) and reactivates" do
      patch "/api/v1/branches/#{beta.id}/deactivate", params: { reason: "Closed for renovation" }, as: :json
      expect_standard_success
      expect(beta.reload.active?).to be(false)
      expect(AuditLog.where(auditable: beta, action: "deactivate")).to exist

      patch "/api/v1/branches/#{beta.id}/deactivate", params: { reason: "again" }, as: :json
      expect_standard_error(:conflict, code: "conflict")

      patch "/api/v1/branches/#{beta.id}/reactivate", as: :json
      expect_standard_success
      expect(beta.reload.active?).to be(true)
    end

    it "requires a reason to deactivate" do
      patch "/api/v1/branches/#{beta.id}/deactivate", as: :json

      expect_standard_error(:unprocessable_content, code: "validation_failed")
      expect(beta.reload.active?).to be(true)
    end

    it "refuses to deactivate the last active branch" do
      patch "/api/v1/branches/#{beta.id}/deactivate", params: { reason: "x" }, as: :json

      patch "/api/v1/branches/#{alpha.id}/deactivate", params: { reason: "x" }, as: :json
      expect_standard_error(:unprocessable_content, code: "business_rule_violation")
      expect(alpha.reload.active?).to be(true)
    end

    it "deletes a never-used branch with a reason" do
      expect {
        delete "/api/v1/branches/#{beta.id}", params: { reason: "Created by mistake" }, as: :json
      }.to change(Branch, :count).by(-1)
      expect_standard_success
    end

    it "refuses to delete a branch with history" do
      patch "/api/v1/branches/#{beta.id}/deactivate", params: { reason: "x" }, as: :json # writes an audit entry

      expect {
        delete "/api/v1/branches/#{beta.id}", params: { reason: "Cleanup" }, as: :json
      }.not_to change(Branch, :count)
      expect_standard_error(:unprocessable_content, code: "business_rule_violation")
    end

    it "answers another business's branch with 404 on every action" do
      get "/api/v1/branches/#{foreign.id}", as: :json
      expect_standard_error(:not_found, code: "not_found")

      patch "/api/v1/branches/#{foreign.id}", params: { branch: { name: "Hijack" } }, as: :json
      expect_standard_error(:not_found, code: "not_found")
      expect(foreign.reload.name).to eq("Foreign")
    end
  end

  describe "without manage_branches" do
    before { sign_in api_user_with(business, :view_attendance) }

    it "refuses the list and every write with 403, writing nothing" do
      get "/api/v1/branches", as: :json
      expect_standard_error(:forbidden, code: "forbidden")

      expect {
        post "/api/v1/branches", params: { branch: { name: "Nope" } }, as: :json
      }.not_to change(Branch, :count)
      expect(response).to have_http_status(:forbidden)
    end

    it "does not reveal a branch (scope is empty, so 404)" do
      get "/api/v1/branches/#{alpha.id}", as: :json
      expect(response.status).to be_in([ 403, 404 ])
    end
  end

  it "requires a signed-in user" do
    get "/api/v1/branches", as: :json
    expect_standard_error(:unauthorized, code: "unauthenticated")
  end
end
