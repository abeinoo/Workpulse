require "rails_helper"

# GET /api/v1/me — the signed-in user's own context, resolved exactly as
# authorization resolves it (Api::V1::MeSerializer).
RSpec.describe "API v1 — GET /me", type: :request do
  let(:business) do
    create(:business, name: "Gedo", timezone: "Africa/Cairo", default_locale: "ar", currency: "EGP",
                      business_day_start_hour: 6)
  end
  let(:branch_a) { create(:branch, business: business, name: "Alpha") }
  let(:branch_b) { create(:branch, business: business, name: "Beta") }
  let(:shift)    { create(:shift, :fixed_time, business: business) }

  def get_me(headers = {})
    get "/api/v1/me", headers: headers, as: :json
  end

  describe "a staff user with a branch-scoped role" do
    let(:user) do
      api_user_with(business, :view_attendance, :manage_attendance, :view_expenses,
                    scopes: { "view_attendance" => "all_branches", "view_expenses" => "self" })
        .tap do |u|
          manage_branch!(u, branch_a, permissions: [ :manage_attendance ])
          u.update!(employee_code: "E-7", preferred_locale: "en")
          create(:shift_assignment, user: u, branch: branch_b, shift: shift,
                                    effective_from: BusinessDay.current(context: business) - 10)
        end
    end

    before do
      branch_a
      branch_b
      sign_in user
    end

    it "answers in the standard contract, uncached" do
      get_me
      expect_standard_success
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    it "returns the user's identity, employee data and business context" do
      get_me
      data = api_data

      expect(data["user"]).to include("id" => user.id, "full_name" => user.full_name, "owner" => false,
                                      "active" => true, "preferred_locale" => "en")
      expect(data["employee"]).to include("employee_code" => "E-7", "checkin_branch_ids" => [ branch_b.id ],
                                          "current_branch" => { "id" => branch_b.id, "name" => "Beta" })
      expect(data["business"]).to include("id" => business.id, "name" => "Gedo", "timezone" => "Africa/Cairo",
                                          "default_locale" => "ar", "currency" => "EGP",
                                          "business_day_start_hour" => 6,
                                          "business_date" => BusinessDay.current(context: business).iso8601)
    end

    it "returns the effective permissions and each permission's own resolved scope" do
      get_me
      access = api_data["access"]

      expect(access["role"]).to eq("staff")
      expect(access["permissions"]).to eq(%w[manage_attendance view_attendance view_expenses])
      expect(access["scopes"]["view_attendance"]).to eq("type" => "branch", "scope" => "all_branches",
                                                        "branch_ids" => "all")
      expect(access["scopes"]["manage_attendance"]).to eq("type" => "branch", "scope" => "selected_branches",
                                                          "branch_ids" => [ branch_a.id ])
      expect(access["scopes"]["view_expenses"]).to include("type" => "branch", "scope" => "self")
      expect(access["branches"].map { |b| b["id"] }).to contain_exactly(branch_a.id, branch_b.id)
    end

    it "agrees with the backend's own authorization decisions" do
      get_me
      scopes = api_data["access"]["scopes"]

      %w[view_attendance manage_attendance view_expenses].each do |permission|
        grant = OrganizationAccess::BranchAccess.for(user, permission)
        expected = grant.all? ? "all" : Array(grant.branch_ids).sort
        expect(scopes[permission]["branch_ids"]).to eq(expected), permission
      end
      expect(api_data["access"]["permissions"]).to all(satisfy { |p| user.can?(p) })
    end

    it "contains no secrets and nothing about other users" do
      other = create(:user, business: business, email: "other@example.com")
      get_me
      body = response.body

      expect(body).not_to include("encrypted_password", "reset_password", user.encrypted_password)
      expect(body).not_to include(other.email)
    end

    it "reports the cookie realm and the request locale" do
      get_me
      expect(api_data["session"]).to include("realm" => "cookie", "api_session_id" => nil)
      expect(api_data["session"]["locale"]).to be_in(%w[en ar])
    end
  end

  it "gives the owner every permission with every branch and warehouse" do
    owner = create(:user, :owner, business: business)
    branch_a
    sign_in owner
    get_me
    access = api_data["access"]

    expect(access["role"]).to eq("owner")
    expect(access["permissions"]).to eq(PermissionRole::ALL_PERMISSIONS.sort)
    expect(access["scopes"].values.select { |s| s["type"] == "branch" }.map { |s| s["branch_ids"] }.uniq).to eq([ "all" ])
    expect(access["scopes"].values.select { |s| s["type"] == "warehouse" }.map { |s| s["warehouse_ids"] }.uniq).to eq([ "all" ])
    expect(access["branches"].map { |b| b["id"] }).to include(branch_a.id)
  end

  it "returns a warehouse permission's own Selected Warehouses reach" do
    north = business.warehouses.create!(name: "North Store")
    business.warehouses.create!(name: "South Store")
    role  = scoped_inventory_role(business, %w[view_warehouses], scope: "selected_warehouses", warehouses: [ north ])
    user  = create(:user, business: business, permission_role: role)
    sign_in user
    get_me

    expect(api_data["access"]["scopes"]["view_warehouses"]).to eq(
      "type" => "warehouse", "scope" => "selected_warehouses", "warehouse_ids" => [ north.id ]
    )
    expect(api_data["access"]["scopes"]["view_warehouses"]["warehouse_ids"]).to eq(user.inventory_warehouse_ids(:view_warehouses))
  end

  it "gives an employee without a role no permissions, no scopes and their self-service capabilities" do
    sign_in create(:user, business: business, allow_mobile_attendance: true)
    get_me
    access = api_data["access"]

    expect(access).to include("permissions" => [], "scopes" => {}, "branches" => [], "assigned_role" => nil)
    expect(access["self_service"]).to include("can_check_in" => true, "can_create_requests" => true)
  end

  it "reports phone sign-in as not available, even with a stored override (compatibility release)" do
    settings = (business.settings || {}).merge("otp_flows" => { "phone_sign_in" => true })
    Business.where(id: business.id).update_all([ "settings = ?", settings.to_json ])
    sign_in create(:user, business: business.reload)
    get_me
    expect(api_data.dig("features", "otp")).to include("phone_sign_in" => false)
  end

  it "requires a signed-in user" do
    get_me
    expect_standard_error(:unauthorized, code: "unauthenticated")
  end
end
