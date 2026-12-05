require "rails_helper"

# The NotRegistered incident (Dec 2026): the Location edit page raised
# OrganizationAccess::LocationWarehouse::NotRegistered on a development server
# booted before the contract's initializer existed. The registration itself was
# correct; lib/development/stale_boot_guard.rb stops such a stale server, and
# spec/architecture/contract_registration_spec.rb keeps every contract wired.
#
# These examples go through the REAL handler registered at boot (nothing is
# stubbed) and check only that the Location pages reach it and render their
# warehouse section, for every kind of location and in Arabic. What the section
# offers is the Location form's own concern
# (spec/requests/admin/location_warehouse_form_spec.rb), so nothing here
# depends on it.
RSpec.describe "Admin: Location pages reach the registered LocationWarehouse handler", type: :request do
  let(:business)  { create(:business) }
  let!(:owner)    { create(:user, :owner, business: business) }
  let!(:shubra)   { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)     { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:central)  { business.warehouses.create!(name: "Nasr Store", kind: "central") }

  before { sign_in owner }

  def page = Nokogiri::HTML(response.body)
  def warehouse_section = page.at_css("[data-testid='location-warehouse-field']")

  def expect_warehouse_section
    expect(response).to have_http_status(:ok)
    expect(page.css("h2").map { _1.text.strip }).to include(I18n.t("admin.branches.form.warehouse_title"))
    expect(warehouse_section).to be_present
  end

  it "uses the Inventory implementation wired by the composition root" do
    expect(OrganizationAccess::LocationWarehouse.handler).to equal(Inventory::LocationWarehouseAssociation)
  end

  it "opens the edit page of a location without a warehouse" do
    get edit_admin_branch_path(shubra)
    expect_warehouse_section
  end

  it "opens the edit page of a location with a warehouse, naming it" do
    expect(Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: nasr.id, warehouse_id: central.id)).to be_ok
    get edit_admin_branch_path(nasr)
    expect_warehouse_section
    expect(warehouse_section.text).to include("Nasr Store")
  end

  it "opens the edit page of a non-sales location, and the new-location page" do
    get edit_admin_branch_path(create(:branch, business: business, name: "Wash", branch_type: "laundry"))
    expect_warehouse_section

    get new_admin_branch_path
    expect_warehouse_section
  end

  it "opens in Arabic" do
    owner.update_column(:preferred_locale, "ar")
    get edit_admin_branch_path(shubra)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("المخزن المرتبط")
    expect(warehouse_section).to be_present
  end
end
