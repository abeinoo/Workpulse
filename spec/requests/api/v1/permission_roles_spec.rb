require "rails_helper"

# /api/v1/permission_roles — the Admin → Roles screens through the same policy
# and role services (grant breadth enforced server-side).
RSpec.describe "API v1 — permission roles", type: :request do
  let(:business) { create(:business, timezone: "UTC") }
  let!(:owner)   { create(:user, :owner, business: business) }
  let(:branch_a) { create(:branch, business: business, name: "Alpha") }
  let(:branch_b) { create(:branch, business: business, name: "Beta") }

  # A non-owner role administrator holding view_employees on Alpha only.
  let(:admin) do
    user = api_user_with(business, :manage_roles, :view_employees, scopes: { "view_employees" => "selected_branches" })
    manage_branch!(user, branch_a)
    user
  end

  # `over` replaces top-level attributes of the role (whole hashes / arrays, not merged).
  def role_payload(**over)
    { permission_role: { name: "Supervisors", permissions: %w[view_employees],
                         permission_scopes: { "view_employees" => "selected_branches" },
                         branch_scopes: { "view_employees" => [ branch_a.id ] } }.merge(over) }
  end

  it "refuses every endpoint without manage_roles (403)" do
    sign_in api_user_with(business, :view_employees, scopes: { "view_employees" => "all_branches" })
    get "/api/v1/permission_roles"
    expect_standard_error(:forbidden, code: "forbidden")
  end

  describe "catalog" do
    it "lists the catalogue and only what a non-owner may grant" do
      branch_b
      sign_in admin
      get "/api/v1/permission_roles/catalog"
      expect_standard_success
      expect(api_data["groups"].map { _1["key"] }).to include("employees", "performance")
      expect(api_data["dependencies"]).to include("manage_reviews" => [ "view_monthly_reviews" ])
      expect(api_data["scope_options"]["view_employees"]).to include("selected_branches", "all_branches")
      expect(api_data["grantable_permissions"]).to match_array(admin.permission_role.permissions)
      expect(api_data["all_branches_grantable"]).to be(false)
      expect(api_data["branch_options"].map { _1["name"] }).to eq([ "Alpha" ])
    end
  end

  describe "reads" do
    it "lists roles with member counts and shows one with scopes and members" do
      sign_in admin
      get "/api/v1/permission_roles"
      expect_standard_success
      row = api_data.find { _1["id"] == admin.permission_role_id }
      expect(row).to include("member_count" => 1)
    end

    it "shows a role's permissions, scopes, selected branches and members" do
      sign_in admin
      get "/api/v1/permission_roles/#{admin.permission_role_id}"
      expect_standard_success
      expect(api_data).to include("permission_scopes" => include("view_employees" => "selected_branches"),
                                  "branch_scopes" => { "view_employees" => [ branch_a.id ] },
                                  "members" => [ { "id" => admin.id, "full_name" => admin.full_name } ])
    end

    it "is a 404 for another business's role" do
      foreign = create(:business).permission_roles.create!(name: "Foreign", permissions: [])
      sign_in owner
      get "/api/v1/permission_roles/#{foreign.id}"
      expect_standard_error(:not_found, code: "not_found")
    end
  end

  describe "create" do
    it "creates a role within the caller's own grants (selected branch audited)" do
      sign_in admin
      expect { post "/api/v1/permission_roles", params: role_payload, as: :json }.to change(PermissionRole, :count).by(1)
      expect_standard_success(:created)
      expect(api_data).to include("name" => "Supervisors", "branch_scopes" => { "view_employees" => [ branch_a.id ] })
      expect(AuditLog.where(auditable_type: "PermissionRole", auditable_id: api_data["id"])).to exist
    end

    it "refuses a permission the caller does not hold (422, nothing saved)" do
      sign_in admin
      payload = role_payload(permissions: %w[view_employees view_payroll],
                             permission_scopes: { "view_employees" => "selected_branches", "view_payroll" => "selected_branches" })
      expect { post "/api/v1/permission_roles", params: payload, as: :json }.not_to change(PermissionRole, :count)
      expect_standard_error(:unprocessable_content, code: "validation_failed")
    end

    it "refuses all_branches from a non-owner" do
      sign_in admin
      payload = role_payload(permission_scopes: { "view_employees" => "all_branches" }, branch_scopes: {})
      expect { post "/api/v1/permission_roles", params: payload, as: :json }.not_to change(PermissionRole, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "refuses a branch beyond the caller's own reach" do
      sign_in admin
      payload = role_payload(branch_scopes: { "view_employees" => [ branch_b.id ] })
      expect { post "/api/v1/permission_roles", params: payload, as: :json }.not_to change(PermissionRole, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "update / delete" do
    let(:payroll_role) do
      business.permission_roles.create!(name: "Payroll", permissions: %w[view_payroll],
                                        permission_scopes: { "view_payroll" => "all_branches" })
    end

    it "refuses to edit a role above the caller's own (403)" do
      sign_in admin
      patch "/api/v1/permission_roles/#{payroll_role.id}", params: { permission_role: { name: "Mine" } }, as: :json
      expect_standard_error(:forbidden, code: "forbidden")
      expect(payroll_role.reload.name).to eq("Payroll")
    end

    it "lets the owner rename a role" do
      sign_in owner
      patch "/api/v1/permission_roles/#{payroll_role.id}", params: { permission_role: { name: "Payroll team" } }, as: :json
      expect_standard_success
      expect(api_data["name"]).to eq("Payroll team")
    end

    it "keeps the Selected Branches lists when an update omits branch_scopes" do
      sign_in admin
      post "/api/v1/permission_roles", params: role_payload, as: :json
      role_id = api_data["id"]

      patch "/api/v1/permission_roles/#{role_id}", params: { permission_role: { name: "Renamed" } }, as: :json
      expect_standard_success
      expect(api_data).to include("name" => "Renamed", "branch_scopes" => { "view_employees" => [ branch_a.id ] })
    end

    it "replaces the Selected Branches lists when an update sends branch_scopes" do
      role = business.permission_roles.create!(name: "Scoped", permissions: %w[view_employees],
                                               permission_scopes: { "view_employees" => "selected_branches" })
      branch_b
      sign_in owner
      patch "/api/v1/permission_roles/#{role.id}",
            params: { permission_role: { branch_scopes: { "view_employees" => [ branch_a.id, branch_b.id ] } } }, as: :json
      expect_standard_success
      expect(api_data["branch_scopes"]["view_employees"]).to match_array([ branch_a.id, branch_b.id ])
    end

    it "refuses to delete a role that still has members (409)" do
      create(:user, business: business, permission_role: payroll_role)
      sign_in owner
      delete "/api/v1/permission_roles/#{payroll_role.id}", as: :json
      expect_standard_error(:conflict, code: "conflict")
      expect(PermissionRole.exists?(payroll_role.id)).to be(true)
    end

    it "deletes an empty role" do
      sign_in owner
      delete "/api/v1/permission_roles/#{payroll_role.id}", as: :json
      expect_standard_success
      expect(PermissionRole.exists?(payroll_role.id)).to be(false)
    end
  end

  describe "members" do
    let(:employee) { create(:user, business: business) }

    it "assigns and removes a role member" do
      sign_in owner
      role = business.permission_roles.create!(name: "Viewers", permissions: [])
      post "/api/v1/permission_roles/#{role.id}/assign_user", params: { user_id: employee.id }, as: :json
      expect_standard_success
      expect(employee.reload.permission_role_id).to eq(role.id)
    end

    it "removes a member" do
      role = business.permission_roles.create!(name: "Viewers", permissions: [])
      employee.update!(permission_role: role)
      sign_in owner
      delete "/api/v1/permission_roles/#{role.id}/remove_user", params: { user_id: employee.id }
      expect_standard_success
      expect(employee.reload.permission_role_id).to be_nil
    end

    it "refuses to give a role above the caller's own (403)" do
      role = business.permission_roles.create!(name: "Payroll", permissions: %w[view_payroll],
                                               permission_scopes: { "view_payroll" => "all_branches" })
      sign_in admin
      post "/api/v1/permission_roles/#{role.id}/assign_user", params: { user_id: employee.id }, as: :json
      expect_standard_error(:forbidden, code: "forbidden")
      expect(employee.reload.permission_role_id).to be_nil
    end

    it "never changes the owner's role" do
      role = business.permission_roles.create!(name: "Viewers", permissions: [])
      sign_in admin
      post "/api/v1/permission_roles/#{role.id}/assign_user", params: { user_id: owner.id }, as: :json
      expect_standard_error(:forbidden, code: "forbidden")
    end
  end
end
