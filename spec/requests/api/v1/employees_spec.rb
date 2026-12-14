require "rails_helper"

# /api/v1/employees (read): UserPolicy scope and show?.
RSpec.describe "API v1 — employees (read)", type: :request do
  let(:business) { create(:business) }
  let(:branch_a) { create(:branch, business: business, name: "Alpha") }
  let(:branch_b) { create(:branch, business: business, name: "Beta") }
  let(:shift)    { create(:shift, :fixed_time, business: business) }
  let(:today)    { BusinessDay.current(context: business) }

  def employee_at(branch, **attrs)
    create(:user, business: business, **attrs).tap do |user|
      create(:shift_assignment, user: user, branch: branch, shift: shift, effective_from: today - 5)
    end
  end

  let!(:anna)  { employee_at(branch_a, first_name: "Anna", last_name: "A", employee_code: "E-1") }
  let!(:bilal) { employee_at(branch_b, first_name: "Bilal", last_name: "B", employee_code: "E-2") }
  let!(:gone)  { employee_at(branch_a, first_name: "Gone", last_name: "G", active: false) }
  let!(:alien) { create(:user, business: create(:business), first_name: "Alien") }

  # view_employees limited to branch_a.
  let(:viewer) do
    api_user_with(business, :view_employees).tap { |u| manage_branch!(u, branch_a, permissions: [ :view_employees ]) }
  end

  it "lists only active employees inside the caller's view_employees scope, with their branches" do
    sign_in viewer
    get "/api/v1/employees", as: :json

    expect_standard_success
    # The scope's employees plus the caller's own record (as on the web list).
    expect(api_data.map { _1["id"] }).to contain_exactly(anna.id, viewer.id)
    expect(api_data.map { _1["id"] }).not_to include(bilal.id, gone.id, alien.id)
    expect(api_data.find { _1["id"] == anna.id }).to include("employee_code" => "E-1", "active" => true,
                                                             "current_branches" => [ { "id" => branch_a.id, "name" => "Alpha" } ])
  end

  it "filters by status and searches by name or code" do
    sign_in create(:user, :owner, business: business)

    get "/api/v1/employees", params: { status: "inactive" }
    expect(api_data.map { _1["id"] }).to eq([ gone.id ])

    get "/api/v1/employees", params: { q: "E-2" }
    expect(api_data.map { _1["id"] }).to eq([ bilal.id ])

    get "/api/v1/employees", params: { status: "everyone" }
    expect_standard_error(:bad_request, code: "bad_request")
  end

  it "never exposes identity, personal or salary fields" do
    sign_in create(:user, :owner, business: business)
    anna.update_columns(identity_card_number: "29801011234567", address: "Secret street", date_of_birth: Date.new(1990, 1, 1))
    get "/api/v1/employees/#{anna.id}", as: :json

    expect_standard_success
    expect(api_data.keys).not_to include("identity_card_number", "national_id", "address", "date_of_birth",
                                         "emergency_contact_name", "salary", "admin_notes")
    expect(response.body).not_to include("29801011234567", "Secret street")
  end

  it "shows an employee inside the scope and refuses one outside it" do
    sign_in viewer
    get "/api/v1/employees/#{anna.id}", as: :json
    expect_standard_success

    get "/api/v1/employees/#{bilal.id}", as: :json
    expect_standard_error(:forbidden, code: "forbidden")
  end

  it "answers another business's user with 404" do
    sign_in create(:user, :owner, business: business)
    get "/api/v1/employees/#{alien.id}", as: :json
    expect_standard_error(:not_found, code: "not_found")
  end

  it "lets an employee without view_employees see only themselves" do
    sign_in anna
    get "/api/v1/employees/#{anna.id}", as: :json
    expect_standard_success

    get "/api/v1/employees/#{bilal.id}", as: :json
    expect_standard_error(:forbidden, code: "forbidden")

    get "/api/v1/employees", as: :json
    expect(response.status).to be_in([ 200, 403 ])
    expect(api_data.map { _1["id"] }).to eq([ anna.id ]) if response.status == 200
  end

  it "requires a signed-in user" do
    get "/api/v1/employees", as: :json
    expect_standard_error(:unauthorized, code: "unauthenticated")
  end
end
