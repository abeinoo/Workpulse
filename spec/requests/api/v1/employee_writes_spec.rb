require "rails_helper"

# /api/v1/employees writes — OrganizationAccess::SaveEmployee (the web form's
# path) with UserPolicy's attribute tiers; activate / deactivate through
# Accounts.toggle_active!.
RSpec.describe "API v1 — employee writes", type: :request do
  let(:business) { create(:business) }
  let(:branch)   { create(:branch, business: business) }
  let(:shift)    { create(:shift, :fixed_time, business: business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let(:manager) do
    api_user_with(business, :view_employees, :manage_employees,
                  scopes: { "view_employees" => "all_branches", "manage_employees" => "all_branches" })
  end
  let(:employee) do
    create(:user, business: business, first_name: "Sara", job_title: nil).tap do |u|
      create(:shift_assignment, user: u, branch: branch, shift: shift)
    end
  end

  describe "create" do
    it "creates an employee through the shared write path" do
      sign_in manager

      expect {
        post "/api/v1/employees", params: { employee: { first_name: "New", last_name: "Hire", employee_code: "N-1",
                                                       email: "new.hire@example.com", password: "x" } }, as: :json
      }.to change(business.users, :count).by(1)

      expect_standard_success(:created)
      expect(api_data).to include("first_name" => "New", "employee_code" => "N-1", "email" => "new.hire@example.com")
    end

    it "answers invalid input with 422 and writes nothing" do
      sign_in manager
      expect {
        post "/api/v1/employees", params: { employee: { first_name: "" } }, as: :json
      }.not_to change(User, :count)
      expect_standard_error(:unprocessable_content, code: "validation_failed")
    end

    it "is refused without manage_employees" do
      sign_in api_user_with(business, :view_employees)
      expect {
        post "/api/v1/employees", params: { employee: { first_name: "Nope", last_name: "X" } }, as: :json
      }.not_to change(User, :count)
      expect_standard_error(:forbidden, code: "forbidden")
    end
  end

  describe "update" do
    it "lets a manager change employment fields" do
      sign_in manager
      patch "/api/v1/employees/#{employee.id}", params: { employee: { employee_code: "S-9", hire_date: "2026-01-04" } }, as: :json

      expect_standard_success
      expect(employee.reload).to have_attributes(employee_code: "S-9", hire_date: Date.new(2026, 1, 4))
    end

    it "lets an employee edit their own profile but never their employment fields" do
      original_code = employee.employee_code
      sign_in employee
      patch "/api/v1/employees/#{employee.id}", params: { employee: { first_name: "Sarah", employee_code: "HACK",
                                                                      admin_notes: "promote me" } }, as: :json

      expect_standard_success
      expect(employee.reload).to have_attributes(first_name: "Sarah", employee_code: original_code, admin_notes: nil)
    end

    it "ignores `active` and file fields" do
      sign_in manager
      patch "/api/v1/employees/#{employee.id}", params: { employee: { active: false, first_name: "Same" } }, as: :json

      expect_standard_success
      expect(employee.reload).to have_attributes(active: true, first_name: "Same")
    end

    # The role grants a permission the caller does not hold (privilege escalation).
    it "refuses a role the caller may not assign, writing nothing" do
      role = business.permission_roles.create!(name: "Adjustment approver", permissions: %w[view_adjustments approve_adjustments],
                                               permission_scopes: { "view_adjustments" => "all_branches", "approve_adjustments" => "all_branches" })
      roles_manager = api_user_with(business, :view_employees, :manage_employees, :manage_roles,
                                    scopes: { "view_employees" => "all_branches", "manage_employees" => "all_branches" })
      sign_in roles_manager

      patch "/api/v1/employees/#{employee.id}", params: { employee: { permission_role_id: role.id, first_name: "Changed" } }, as: :json

      expect_standard_error(:unprocessable_content, code: "validation_failed")
      expect(api_json.dig("error", "details")).to include(include("field" => "permission_role_id"))
      expect(employee.reload).to have_attributes(permission_role_id: nil, first_name: "Sara")
    end

    it "answers another business's employee with 404" do
      sign_in manager
      alien = create(:user, business: create(:business), first_name: "Alien")
      patch "/api/v1/employees/#{alien.id}", params: { employee: { first_name: "Hijack" } }, as: :json

      expect_standard_error(:not_found, code: "not_found")
      expect(alien.reload.first_name).to eq("Alien")
    end
  end

  describe "activate / deactivate" do
    it "deactivates and reactivates, answering 409 when already in that state" do
      sign_in owner

      patch "/api/v1/employees/#{employee.id}/deactivate", as: :json
      expect_standard_success
      expect(employee.reload.active?).to be(false)

      patch "/api/v1/employees/#{employee.id}/deactivate", as: :json
      expect_standard_error(:conflict, code: "conflict")

      patch "/api/v1/employees/#{employee.id}/activate", as: :json
      expect_standard_success
      expect(employee.reload.active?).to be(true)
    end

    it "never changes the owner or the caller" do
      sign_in owner
      patch "/api/v1/employees/#{owner.id}/deactivate", as: :json
      expect(response).to have_http_status(:forbidden)
      expect(owner.reload.active?).to be(true)
    end

    it "is refused to an employee acting on someone else" do
      sign_in employee
      other = create(:user, business: business)
      patch "/api/v1/employees/#{other.id}/deactivate", as: :json
      expect(response).to have_http_status(:forbidden)
      expect(other.reload.active?).to be(true)
    end
  end
end
