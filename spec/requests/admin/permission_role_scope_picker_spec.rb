require "rails_helper"

# P6.2 (2026-11-28): compact inventory permission rows and the one shared
# warehouse scope picker. UI only — these examples pin that the form still
# submits exactly the same fields, that the picker submits nothing of its
# own, and that the chips describe the saved state truthfully.
RSpec.describe "Role Edit — compact rows and shared scope picker (P6.2)", type: :request do
  include PermissionRolesHelper

  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main Store") }
  let!(:annex)   { business.warehouses.create!(name: "Annex Store") }
  let!(:closed)  { business.warehouses.create!(name: "Closed Store").tap { _1.update!(status: "inactive") } }
  let!(:role) do
    inventory_role!(business, name: "Storekeepers",
                              permissions: %w[view_goods_receipts create_goods_receipts approve_goods_receipts confirm_goods_receipts
                                              void_goods_receipts view_suppliers],
                              permission_scopes: { "approve_goods_receipts" => "branch_warehouse" }, warehouses: [ main ])
  end
  let(:scoped) { PermissionRolesHelper::INVENTORY_DISPLAY_SECTIONS.values.flatten.select { PermissionRole.warehouse_scopable?(_1) } }

  def doc = Nokogiri::HTML(response.body)
  def chip(perm) = doc.at_css("[data-testid='scope-chip-#{perm}']")
  def t(...) = I18n.t(...) # what the helper calls outside a view
  def scope_t(key, **opts) = I18n.t("admin.permission_roles.warehouse_scope.#{key}", **opts)

  # A form control is submitted only if it has a name and belongs to the form.
  def submitted_names(scope)
    scope.css("input[name], select[name], textarea[name]").reject { _1["form"].present? || _1["disabled"] }.map { _1["name"] }
  end

  before do
    role.update_column(:permission_scopes, role.permission_scopes.except("confirm_goods_receipts"))
    select_warehouses!(role, [ main, annex ], permissions: %w[void_goods_receipts])
    select_warehouses!(role, [], permissions: %w[view_goods_receipts])
    sign_in owner
    get edit_admin_permission_role_path(role)
  end

  it "renders compact rows: name, capability and chip on one line; description and Required by collapsed in Details" do
    card = doc.at_css("[data-testid='permission-card-create_goods_receipts']")
    line = card.at_css(".permission-card__line")
    expect(line.at_css("#perm_create_goods_receipts")).to be_present
    expect(line.at_css("[data-testid='capability-create_goods_receipts']")).to be_present
    expect(line.at_css("[data-testid='scope-chip-create_goods_receipts']")).to be_present
    details = card.at_css("[data-testid='permission-details-create_goods_receipts']")
    expect(details.name).to eq("details")
    expect(details["open"]).to be_nil
    expect(details.text).to include(I18n.t("admin.permission_roles.permission_descriptions.create_goods_receipts"))
    expect(card.at_css(".permission-deps:not(.permission-deps--dependents)").text).to include(I18n.t("admin.permission_roles.form.requires"))
    expect(doc.at_css("[data-testid='permission-details-view_goods_receipts'] [data-testid='required-by-view_goods_receipts']")).to be_present
    expect(doc.at_css("[data-testid='permission-badge-manage_inventory-broad']").ancestors(".permission-card__line")).to be_present
  end

  it "keeps every scope field name and value as before, and carries only the selected ids" do
    scoped.each do |perm|
      row = doc.at_css("[data-testid='warehouse-scope-#{perm}']")
      expect(row.at_css("select[name='permission_role[permission_scopes][#{perm}]']")).to be_present, perm
      expect(row.css("input[type='hidden'][name='permission_role[warehouse_scopes][#{perm}][]']").first["value"]).to eq(""), perm
      expect(row.css("input[type='checkbox']")).to be_empty, perm # no per-row warehouse list any more
    end
    void_row = doc.at_css("[data-testid='warehouse-scope-void_goods_receipts']")
    expect(void_row.at_css("select option[selected]")["value"]).to eq("selected_warehouses")
    expect(void_row.css("input[data-scope-id]").map { [ _1["name"], _1["value"].to_i ] })
      .to eq([ [ "permission_role[warehouse_scopes][void_goods_receipts][]", annex.id ],
               [ "permission_role[warehouse_scopes][void_goods_receipts][]", main.id ] ])
    expect(doc.css("input[type='checkbox'][name='permission_role[permissions][]']").size)
      .to eq(PermissionRole::PERMISSION_GROUPS.values.flatten.uniq.size)
  end

  it "renders the picker once and nothing in it is submitted" do
    picker = doc.css("[data-testid='scope-picker']")
    expect(picker.size).to eq(1)
    expect(picker.first.name).to eq("dialog")
    expect(submitted_names(picker.first)).to be_empty
    expect(picker.first.css("input[type='radio']").map { _1["form"] }.uniq).to eq([ "inventory-scope-picker-detached" ])
    expect(doc.at_css("form#inventory-scope-picker-detached, #inventory-scope-picker-detached")).to be_nil
  end

  it "summarises every state on the chip, from the saved data" do
    expect(chip(:create_goods_receipts).text.squish).to include(scope_t("chip.selected", count: 1))
    expect(chip(:approve_goods_receipts).text.squish).to include(scope_t("chip.branch"))
    expect(chip(:confirm_goods_receipts).text.squish).to include(scope_t("chip.missing"))
    expect(chip(:view_goods_receipts).text.squish).to include(scope_t("chip.empty"))
    expect(chip(:void_goods_receipts).text.squish).to include(scope_t("chip.all", count: 2)) # both active warehouses, explicitly
    expect(chip(:approve_stock_issues).text.squish).to include(scope_t("chip.not_granted"))
    expect(chip(:approve_stock_issues)["disabled"]).to be_present
    expect(chip(:create_goods_receipts)["aria-haspopup"]).to eq("dialog")
    expect(chip(:create_goods_receipts).text).to include(scope_t("chip.open", permission: "Create Goods Receipts"))
  end

  it "gives business-wide permissions a plain label, never a scope control" do
    tag = doc.at_css("[data-testid='scope-business-wide-manage_suppliers']")
    expect(tag.name).to eq("span")
    expect(tag.text.squish).to eq(scope_t("business_wide"))
    expect(doc.at_css("[data-testid='scope-chip-manage_suppliers']")).to be_nil
    expect(doc.at_css("select[name='permission_role[permission_scopes][manage_suppliers]']")).to be_nil
  end

  # 2026-12-01: Manage Products has an OPTIONAL warehouse scope (only for
  # Exclude this product from this warehouse) — a scope control, marked
  # optional, with its explanation; never a business-wide chip.
  it "gives Manage Products an optional scope control with its hint" do
    row = doc.at_css("[data-testid='warehouse-scope-manage_products']")
    expect(row["data-scope-optional"]).to eq("true")
    expect(doc.at_css("[data-testid='scope-business-wide-manage_products']")).to be_nil
    expect(doc.at_css("[data-testid='optional-scope-hint-manage_products']").text.squish)
      .to eq(scope_t("optional_hint.manage_products"))
    expect(doc.at_css("[data-testid='warehouse-scope-create_goods_receipts']")["data-scope-optional"]).to be_nil
  end

  it "lists inactive warehouses in the picker, labelled; selecting them is limited in the browser and refused by the server" do
    option = doc.at_css("[data-testid='scope-picker-option-#{closed.id}']")
    expect(option["data-active"]).to eq("false")
    expect(option.text).to include(scope_t("inactive"))
    patch admin_permission_role_path(role), params: { permission_role: {
      name: role.name, permissions: [ "", *role.permissions ],
      permission_scopes: role.permission_scopes.merge("confirm_goods_receipts" => "branch_warehouse",
                                                      "view_goods_receipts" => "selected_warehouses"),
      warehouse_scopes: { "view_goods_receipts" => [ "", closed.id.to_s ], "create_goods_receipts" => [ "", main.id.to_s ],
                          "void_goods_receipts" => [ "", main.id.to_s ] }
    } }
    expect(response).to have_http_status(:unprocessable_content) # inactive for a new grant
  end

  it "shows the picker's texts and the chips in Arabic, right to left" do
    owner.update!(preferred_locale: "ar")
    get edit_admin_permission_role_path(role)
    expect(doc.at_css("html")["dir"]).to eq("rtl")
    picker = doc.at_css("[data-testid='scope-picker']")
    expect(picker.text).to include(scope_t("picker.title", locale: :ar), scope_t("picker.select_listed", locale: :ar),
                                   scope_t("picker.clear", locale: :ar), scope_t("picker.explicit_list", locale: :ar))
    expect(chip(:create_goods_receipts).text).to include(scope_t("chip.selected", count: 1, locale: :ar))
    expect(picker.css(".scope-picker__option bdi").map(&:text)).to include("Main Store", "Annex Store")
  end

  it "has every chip and picker text in English and Arabic" do
    keys = %w[chip.open chip.not_granted chip.missing chip.empty chip.branch chip.all chip.selected picker.title
              picker.select_listed picker.clear picker.explicit_list picker.count picker.apply details business_wide]
    keys.each { |key| %i[en ar].each { expect(I18n.exists?("admin.permission_roles.warehouse_scope.#{key}", _1)).to be(true), "#{_1} #{key}" } }
    expect(inventory_scope_chip_labels.values).to all(be_a(String))
    expect(inventory_scope_chip_labels[:selected]).to include("__COUNT__")
  end
end
