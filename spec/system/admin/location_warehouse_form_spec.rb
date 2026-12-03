require "rails_helper"

# Locations redesign: the Location form's optional associated warehouse in a
# browser — English LTR on a desktop and Arabic RTL on a phone (Chrome device
# emulation: a real headless window cannot shrink below ~500px). Choosing,
# replacing and removing the warehouse round-trips through the real form.
RSpec.describe "Location form — associated warehouse (browser)", type: :system do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:central) { business.warehouses.create!(name: "Central Store", kind: "central") }
  let!(:spare)   { business.warehouses.create!(name: "Spare Store", kind: "central") }

  def emulate(width)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: 900, deviceScaleFactor: 1, mobile: width < 600)
  end

  def no_horizontal_overflow? = page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1")
  def linked = Warehouse.where(associated_branch_id: shubra.id).pluck(:name)

  after { page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride") }

  it "chooses, replaces and removes the warehouse on a desktop (English)" do
    emulate(1280)
    sign_in owner
    visit edit_admin_branch_path(shubra)
    expect(page).to have_css("h2", text: I18n.t("admin.branches.form.warehouse_title"))

    select "Central Store", from: "branch_associated_warehouse_id"
    click_button I18n.t("admin.branches.edit.submit")
    expect(page).to have_css("[data-testid='location-associated-warehouse']", text: "Central Store")
    expect(linked).to eq([ "Central Store" ])

    visit edit_admin_branch_path(shubra)
    select "Spare Store", from: "branch_associated_warehouse_id"
    click_button I18n.t("admin.branches.edit.submit")
    expect(page).to have_css("[data-testid='location-associated-warehouse']", text: "Spare Store")

    visit edit_admin_branch_path(shubra)
    select I18n.t("admin.branches.form.warehouse_none"), from: "branch_associated_warehouse_id"
    click_button I18n.t("admin.branches.edit.submit")
    expect(page).to have_css("[data-testid='location-associated-warehouse']", text: I18n.t("admin.branches.no_associated_warehouse"))
    expect(linked).to be_empty
    expect(no_horizontal_overflow?).to be(true)
  end

  it "works in Arabic (RTL) on a phone-sized screen" do
    owner.update!(preferred_locale: "ar")
    emulate(390)
    sign_in owner
    visit new_admin_branch_path

    expect(page).to have_css("html[dir='rtl']")
    expect(page).to have_css("h2", text: "المخزن المرتبط")
    field = find("#branch_associated_warehouse_id")
    expect(field.find("option[selected], option:first-child", match: :first).text).to eq("بلا مخزن")
    expect(page.evaluate_script("document.getElementById('branch_associated_warehouse_id').getBoundingClientRect().width")).to be <= 390
    expect(no_horizontal_overflow?).to be(true)

    fill_in "branch_name", with: "مغسلة الشروق"
    select I18n.t("admin.branches.branch_types.laundry", locale: :ar), from: "branch_branch_type"
    select "Central Store", from: "branch_associated_warehouse_id"
    click_button I18n.t("admin.branches.new.submit", locale: :ar)

    expect(page).to have_css("[data-testid='location-associated-warehouse']", text: "Central Store")
    expect(Warehouse.find(central.id).associated_branch.name).to eq("مغسلة الشروق")
  end

  # 2026-12-03: warehouses are created only from a location.
  it "creates a new warehouse from the location form; the name field appears only for that choice (English)" do
    emulate(1280)
    sign_in owner
    visit edit_admin_branch_path(shubra)

    expect(page).to have_css("[data-testid='location-new-warehouse']", visible: :hidden)
    select I18n.t("admin.branches.form.warehouse_create_new"), from: "branch_associated_warehouse_id"
    expect(page).to have_field("branch_new_warehouse_name", visible: :visible)
    fill_in "branch_new_warehouse_name", with: "Shubra Store"
    click_button I18n.t("admin.branches.edit.submit")

    expect(page).to have_css("[data-testid='location-associated-warehouse']", text: "Shubra Store")
    expect(Warehouse.find_by!(name: "Shubra Store")).to have_attributes(kind: "central", branch_id: nil, associated_branch_id: shubra.id)

    visit edit_admin_branch_path(shubra)
    select "Central Store", from: "branch_associated_warehouse_id"
    expect(page).to have_css("[data-testid='location-new-warehouse']", visible: :hidden)
  end

  it "creates a new warehouse with a new location in Arabic (RTL) on a phone, default name" do
    owner.update!(preferred_locale: "ar")
    emulate(390)
    sign_in owner
    visit new_admin_branch_path

    fill_in "branch_name", with: "مغسلة الشروق"
    select I18n.t("admin.branches.branch_types.laundry", locale: :ar), from: "branch_branch_type"
    select I18n.t("admin.branches.form.warehouse_create_new", locale: :ar), from: "branch_associated_warehouse_id"
    expect(page).to have_field("branch_new_warehouse_name", visible: :visible)
    expect(no_horizontal_overflow?).to be(true)
    click_button I18n.t("admin.branches.new.submit", locale: :ar)

    expect(page).to have_css("[data-testid='location-associated-warehouse']", text: "مغسلة الشروق – المخزن")
  end

  it "the Warehouses page has no Add button" do
    sign_in owner
    visit inventory_warehouses_path
    expect(page).to have_css("[data-testid='warehouse-creation-hint']")
    expect(page).to have_no_link(href: "/inventory/warehouses/new")
  end
end
