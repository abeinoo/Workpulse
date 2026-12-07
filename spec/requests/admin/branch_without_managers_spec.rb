require "rails_helper"

# Branch records carry branch information only (2026-12-06): no Branch Manager
# or Area Manager field, association, validation or parameter remains.
RSpec.describe "Admin::Branches without manager assignments", type: :request do
  let(:business) { create(:business) }
  let(:owner)    { create(:user, :owner, business: business) }
  let(:other)    { create(:user, business: business) }

  before { sign_in owner }

  it "has no manager columns or associations any more" do
    expect(Branch.column_names).not_to include("branch_manager_id", "area_manager_id")
    expect(Branch.reflect_on_association(:branch_manager)).to be_nil
    expect(Branch.reflect_on_association(:area_manager)).to be_nil
    expect(User.new).not_to respond_to(:managed_branch_ids, :area_managed_branch_ids, :manages_branch?, :manages_area?)
  end

  it "renders the new and edit forms without manager fields" do
    get new_admin_branch_path
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("branch[branch_manager_id]", "branch[area_manager_id]")

    branch = create(:branch, business: business)
    get edit_admin_branch_path(branch)
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("branch[branch_manager_id]", "branch[area_manager_id]")
    get admin_branch_path(branch)
    expect(response).to have_http_status(:ok)
  end

  it "creates a branch without any manager" do
    expect {
      post admin_branches_path, params: { branch: { name: "Heliopolis", branch_type: "sales", phone_number: "0100", address: "St 1" } }
    }.to change(Branch, :count).by(1)
    expect(Branch.last).to have_attributes(name: "Heliopolis", phone_number: "0100", address: "St 1", branch_type: "sales")
  end

  it "updates a branch without any manager, ignoring stray manager params" do
    branch = create(:branch, business: business, name: "Old")
    patch admin_branch_path(branch), params: { branch: { name: "New", branch_manager_id: other.id, area_manager_id: other.id } }
    expect(branch.reload.name).to eq("New")
    expect(branch.attributes.keys).not_to include("branch_manager_id", "area_manager_id")
  end
end
