require "rails_helper"

# Characterization (2026-11-27): employees have NO warehouse access of their
# own any more — inventory warehouse access comes only from the explicit
# warehouse scopes on their role's inventory permissions (Role Edit). The
# Employee Create / Edit forms have no Inventory Warehouses section, and a
# crafted assigned_warehouse_ids is not a permitted attribute (dropped by
# strong parameters), on create and on update.
RSpec.describe "Characterization: the employee form has no warehouse access", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:employee) { create(:user, business: business, first_name: "Sara", last_name: "Ali") }
  let!(:warehouse) { Warehouse.create!(business: business, name: "Main") }

  before { sign_in owner }

  it "renders Employee Edit and Employee Create without any warehouse field or section" do
    [ edit_admin_user_path(employee), new_admin_user_path ].each do |path|
      get path
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("assigned_warehouse_ids", "Inventory Warehouses",
                                           I18n.t("admin.users.form.warehouses", default: "Inventory Warehouses"))
    end
  end

  it "ignores a crafted warehouse list on update and on create" do
    patch admin_user_path(employee), params: { user: { first_name: "Sara", assigned_warehouse_ids: [ warehouse.id.to_s ] } }
    expect(response).to redirect_to(admin_users_path)

    post admin_users_path, params: { user: { first_name: "New", last_name: "Hire", email: "new.hire@example.com",
                                             assigned_warehouse_ids: [ warehouse.id.to_s ] } }
    expect(response).to redirect_to(admin_users_path)
    expect(User.find_by!(first_name: "New").inventory_warehouse_ids(:view_products)).to eq([])
  end

  it "never offers the field through the employee policy" do
    expect(UserPolicy.new(owner, employee).permitted_attributes.flat_map { |a| a.is_a?(Hash) ? a.keys : [ a ] })
      .not_to include(:assigned_warehouse_ids)
  end
end
