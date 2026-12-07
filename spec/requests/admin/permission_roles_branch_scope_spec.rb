require "rails_helper"

# Role Edit — branch scopes (2026-12-06): four choices per scopable permission,
# All Branches offered to the owner only, a branch multi-select for Selected
# Branches, retired values shown as such; the server is the only authority
# (direct requests are validated the same way).
RSpec.describe "Admin::PermissionRoles branch scopes", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, business: business).tap { business.update!(owner: _1) } }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr") }
  let!(:foreign) { create(:branch, name: "Foreign") }

  let(:role) do
    business.permission_roles.create!(name: "Reception", permissions: %w[view_employees view_expenses],
                                      permission_scopes: { "view_employees" => "self", "view_expenses" => "self" })
  end

  def options_for(perm)
    Nokogiri::HTML(response.body).css("select#branch_scope_#{perm} option").to_h { [ _1["value"], _1["disabled"].nil? ] }
  end

  describe "as the owner" do
    before { sign_in owner }

    it "offers the four scopes with a prompt, and the branch list with every branch of the business" do
      get edit_admin_permission_role_path(role)
      expect(response).to have_http_status(:ok)
      expect(options_for("view_employees").keys).to eq([ "", "self", "current_shift_branch", "selected_branches", "all_branches" ])
      list = Nokogiri::HTML(response.body).at_css("[data-testid='branch-scope-list-view_employees']")
      expect(list.text).to include("Shubra", "Nasr")
      expect(list.text).not_to include("Foreign")
      expect(response.body).to include(ERB::Util.html_escape(I18n.t("admin.permission_roles.branch_scope.hints.current_shift_branch")))
    end

    # M3 (2026-12-07): the empty-selection warning states the own-records
    # exception, and for view_daily_reconciliation the own-shift-days one.
    %w[en ar].each do |locale|
      it "explains the empty Selected Branches list accurately (#{locale})" do
        dr_role = business.permission_roles.create!(
          name: "DR #{locale}", permissions: %w[view_employees view_daily_reconciliation],
          permission_scopes: { "view_employees" => "selected_branches", "view_daily_reconciliation" => "selected_branches" }
        )
        owner.update!(preferred_locale: locale)
        I18n.with_locale(locale) do
          get edit_admin_permission_role_path(dr_role)
          expect(response).to have_http_status(:ok)
          doc = Nokogiri::HTML(response.body)
          s = "admin.permission_roles.branch_scope"
          expect(doc.at_css("[data-testid='branch-scope-empty-view_daily_reconciliation']").text.strip)
            .to eq(I18n.t("#{s}.empty_selection_own_shift_days"))
          expect(doc.at_css("[data-testid='branch-scope-empty-view_employees']").text.strip).to eq(I18n.t("#{s}.empty_selection"))
          hint = doc.css("[data-testid='branch-scope-view_daily_reconciliation'] [data-scope='selected_branches']").text.strip
          expect(hint).to eq(I18n.t("#{s}.hints.selected_branches_own_shift_days"))
          expect(I18n.t("#{s}.empty_selection_own_shift_days")).not_to eq(I18n.t("#{s}.empty_selection"))
        end
      end
    end

    it "shows a retired value as no valid scope, never preselecting a new one" do
      role.update_column(:permission_scopes, { "view_employees" => "branch", "view_expenses" => "self" })
      get edit_admin_permission_role_path(role)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("select#branch_scope_view_employees option[selected]")).to be_nil
      expect(doc.at_css("[data-testid='branch-scope-legacy-view_employees']")).to be_present
    end

    it "saves Selected Branches with their branches through the form" do
      patch admin_permission_role_path(role), params: { permission_role: {
        name: role.name, permissions: %w[view_employees view_expenses],
        permission_scopes: { view_employees: "selected_branches", view_expenses: "all_branches" },
        branch_scopes: { view_employees: [ "", shubra.id.to_s, nasr.id.to_s ] }
      } }
      expect(response).to redirect_to(admin_permission_role_path(role))
      expect(role.reload.permission_scopes).to include("view_employees" => "selected_branches", "view_expenses" => "all_branches")
      expect(PermissionRoleBranchScope.where(permission_role_id: role.id).pluck(:branch_id)).to contain_exactly(shubra.id, nasr.id)

      get admin_permission_role_path(role)
      chip = Nokogiri::HTML(response.body).at_css("[data-testid='branch-scope-chip-view_employees']")
      expect(chip.text).to include("Shubra", "Nasr")
    end

    it "refuses a missing scope and a branch of another business (direct request)" do
      patch admin_permission_role_path(role), params: { permission_role: {
        name: role.name, permissions: %w[view_employees view_expenses], permission_scopes: { view_employees: "self" }
      } }
      expect(response).to have_http_status(:unprocessable_entity)

      patch admin_permission_role_path(role), params: { permission_role: {
        name: role.name, permissions: %w[view_employees view_expenses],
        permission_scopes: { view_employees: "selected_branches", view_expenses: "self" },
        branch_scopes: { view_employees: [ foreign.id.to_s ] }
      } }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(PermissionRoleBranchScope.count).to eq(0)
    end
  end

  describe "as a non-owner role editor" do
    let(:editor_role) do
      business.permission_roles.create!(name: "Editor", permissions: %w[manage_roles view_employees view_expenses],
                                        permission_scopes: { "view_employees" => "selected_branches", "view_expenses" => "self" })
                               .tap { PermissionRoleBranchScope.create!(business: business, permission_role: _1, permission: "view_employees", branch: shubra) }
    end
    let(:editor) { create(:user, business: business, permission_role: editor_role) }

    before { sign_in editor }

    it "is not offered All Branches, and is offered only branches inside their own access" do
      get new_admin_permission_role_path
      expect(response).to have_http_status(:ok)
      expect(options_for("view_employees").keys).not_to include("all_branches")
      list = Nokogiri::HTML(response.body).at_css("[data-testid='branch-scope-list-view_employees']")
      expect(list.text).to include("Shubra")
      expect(list.text).not_to include("Nasr")
    end

    it "cannot create a role with All Branches or with branches outside their access by a direct request" do
      expect {
        post admin_permission_roles_path, params: { permission_role: {
          name: "Wide", permissions: %w[view_employees], permission_scopes: { view_employees: "all_branches" } } }
      }.not_to change(PermissionRole, :count)
      expect(response).to have_http_status(:unprocessable_entity)

      expect {
        post admin_permission_roles_path, params: { permission_role: {
          name: "Other branch", permissions: %w[view_employees], permission_scopes: { view_employees: "selected_branches" },
          branch_scopes: { view_employees: [ nasr.id.to_s ] } } }
      }.not_to change(PermissionRole, :count)
    end
  end
end
