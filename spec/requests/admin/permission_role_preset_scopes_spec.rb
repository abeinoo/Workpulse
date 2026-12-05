require "rails_helper"

# I6 (owner decision 2026-11-28): a role-type preset never introduces an
# inventory permission whose warehouse scope the user has not seen and chosen.
#   * Server-side, a role saved with a preset and NO permissions ticked gets the
#     preset's permissions EXCEPT the warehouse-scoped inventory ones (they need
#     an explicit scope, which only the user can choose) — so it saves, and
#     grants no inventory warehouse access.
#   * In the browser, "Apply defaults" ticks those permissions visibly, each
#     with its scope row; a missing scope is refused with a message naming it.
# Saved roles are not touched.
RSpec.describe "Role-type presets and inventory warehouse scopes (I6)", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:main)    { business.warehouses.create!(name: "Main") }

  let(:accountant_scopable) { PermissionRole::DEFAULT_PERMISSIONS_BY_ROLE_TYPE["accountant"] & PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS }

  before { sign_in owner }

  it "has a preset that includes warehouse-scoped inventory permissions (the case this guards)" do
    expect(accountant_scopable).to include("view_goods_receipts", "view_inventory_reports")
  end

  # NOTE: the accountant preset is also refused for an UNRELATED, pre-existing
  # reason outside inventory (view_sales_transactions_verification without
  # its view_daily_reconciliation dependency) — reported, not changed here.
  # These examples therefore check the inventory part: no hidden warehouse-
  # scoped permission and no warehouse-scope refusal.
  it "fills a preset-only role without hidden inventory permissions, so no scope the user never saw is demanded" do
    post admin_permission_roles_path, params: { permission_role: { name: "Accounts", role_type: "accountant", permissions: [ "" ] } }

    role = controller.instance_variable_get(:@permission_role)
    expect(role.permissions).to include("view_finance_dashboard", "view_expenses")
    expect(role.permissions & PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS).to be_empty
    expect(role.errors[:permission_scopes]).to be_empty # no warehouse scope demanded
  end

  it "applies the same rule to a preset role built outside the form (model level)" do
    role = business.permission_roles.build(name: "Console accounts", role_type: "accountant")
    role.valid?
    expect(role.permissions & PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS).to be_empty
    expect(role.errors[:permission_scopes]).to be_empty
  end

  it "saves a preset-only role whose preset is otherwise valid, granting no inventory warehouse access" do
    stub_const("PermissionRole::DEFAULT_PERMISSIONS_BY_ROLE_TYPE",
               PermissionRole::DEFAULT_PERMISSIONS_BY_ROLE_TYPE.merge("accountant" => %w[view_finance_dashboard view_goods_receipts view_inventory_reports]))
    expect do
      post admin_permission_roles_path, params: { permission_role: { name: "Accounts", role_type: "accountant", permissions: [ "" ] } }
    end.to change(PermissionRole, :count).by(1)
    role = PermissionRole.find_by!(name: "Accounts")
    expect(role.permissions).to eq(%w[view_finance_dashboard])
    holder = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
    expect(User.find(holder.id).inventory_warehouse_ids(:view_goods_receipts)).to eq([])
  end

  it "keeps inventory permissions the user ticked explicitly — and then requires their scope, naming the permission" do
    post admin_permission_roles_path, params: { permission_role: {
      name: "Accounts", role_type: "accountant", permissions: %w[view_finance_dashboard view_goods_receipts]
    } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include(CGI.escapeHTML(I18n.t("admin.permission_roles.errors.warehouse_scope.required",
                                                            permissions: I18n.t("admin.permission_roles.permissions.view_goods_receipts"))))
    expect(response.body).to include('data-testid="warehouse-scope-view_goods_receipts"')

    post admin_permission_roles_path, params: { permission_role: {
      name: "Accounts", role_type: "accountant", permissions: %w[view_finance_dashboard view_goods_receipts],
      permission_scopes: { "view_goods_receipts" => "selected_warehouses" }, warehouse_scopes: { "view_goods_receipts" => [ "", main.id.to_s ] }
    } }
    expect(PermissionRole.find_by!(name: "Accounts").warehouse_scopes).to eq("view_goods_receipts" => "selected_warehouses")
  end

  it "exposes the full preset (inventory permissions included) to the browser's Apply defaults, with a scope row for each" do
    get new_admin_permission_role_path
    doc = Nokogiri::HTML(response.body)
    defaults = JSON.parse(doc.at_css("[data-permission-role-form-defaults-value]")["data-permission-role-form-defaults-value"])
    expect(defaults["accountant"]).to include(*accountant_scopable)
    accountant_scopable.each do |perm|
      expect(doc.at_css("[data-testid='warehouse-scope-#{perm}']")).to be_present
    end
    expect(doc.at_css("[data-permission-role-form-target='scopeNotice']")).to be_present
  end

  it "leaves an existing saved role untouched" do
    role = inventory_role!(business, name: "Legacy accounts", role_type: "accountant",
                                     permissions: %w[view_finance_dashboard view_goods_receipts], warehouses: [ main ])
    expect { role.reload.save! }.not_to(change { role.reload.attributes.slice("permissions", "permission_scopes") })
  end
end
