require "rails_helper"

# The main navigation's structure and active state below 1024px.
#
# Until 2026-12-06 this pinned the labelled drawer (collapsible <details>
# groups). The drawer is gone: below 1024px the bottom bar's grid icon opens
# the Menu screen (one card per module), and a module with several pages opens
# its own Menu screen (grouped rows; Employees keeps Attendance & Shifts and
# Performance as nested groups). Each example below keeps the drawer
# example's intent — order, nesting, permission filtering, single-page
# sections, active state, locales — against the Menu and the bottom bar.
# The drawer's collapse mechanics (<details open>, remembered state) have no
# counterpart: module screens list every page, nothing is collapsed.
RSpec.describe "Main navigation — Menu structure and active state", type: :request do
  let(:business)    { create(:business) }
  let(:super_admin) { create(:user, :super_admin, business: business) }
  before { sign_in super_admin }

  def html = Nokogiri::HTML(response.body)
  def card_keys = html.css('[data-testid="menu-grid"] a').map { |a| a["data-testid"].delete_prefix("menu-module-") }
  def card(key) = html.at_css(%([data-testid="menu-module-#{key}"]))
  def group_keys = html.css(".app-menu__group").map { |g| g["data-testid"].delete_prefix("menu-group-") }
  def group_hrefs(key) = html.css(%([data-testid="menu-group-#{key}"] a.app-menu__row)).map { |a| a["href"] }
  def screen_hrefs = html.css("a.app-menu__row").map { |a| a["href"] }
  def bottom_active = html.css('[data-testid="bottom-nav"] a.is-active').map { |a| a["data-testid"] }

  def user_with(*perms)
    role = business.permission_roles.create!(name: "R-#{SecureRandom.hex(3)}", permissions: perms.map(&:to_s))
    create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
  end

  it "department field on user form is a select (no free text)" do
    get new_admin_user_path
    expect(response.body).to include('name="user[department_id]"')
    expect(response.body).not_to include('id="department-suggestions"')
    expect(response.body).not_to include('name="user[department]"')
  end

  describe "administration module" do
    it "renders its Menu screen with the translated title and a back control to the Menu" do
      get menu_section_path(:administration)
      expect(response).to have_http_status(:ok)
      expect(html.at_css(".app-menu__section-title").text.strip).to eq(I18n.t("nav.section_administration"))
      back = html.at_css('[data-testid="menu-back"]')
      expect(back["href"]).to eq(menu_path)
      expect(back.at_css(".visually-hidden").text.strip).to eq(I18n.t("mobile_menu.back_to_menu"))
    end

    it "highlights Menu in the bottom bar when the active page belongs to the module" do
      get admin_settings_path
      expect(bottom_active).to eq([ "bottom-nav-menu" ])
      # aria-current marks the Menu screen itself, not the pages reached through it.
      expect(html.at_css('[data-testid="bottom-nav-menu"]')["aria-current"]).to be_nil
    end

    it "is one card on the Menu, never expanded inline" do
      get menu_path
      expect(card("administration")["href"]).to eq(menu_section_path(:administration))
      expect(html.css("a.app-menu__row")).to be_empty
    end
  end

  it "gives every group heading a unique id — no duplicate HTML ids" do
    get menu_section_path(:employees)
    ids = html.css("[id]").map { |n| n["id"] }
    expect(ids.grep(/\Amenu-group-title-/)).not_to be_empty
    expect(ids.uniq.length).to eq(ids.length)
  end

  it "lists every page of a module at once (nothing collapsed, not an accordion)" do
    get menu_section_path(:employees)
    expect(html.css("details")).to be_empty
    expect(group_keys).to eq(%w[main attendance performance])
    expect(group_keys.map { |k| group_hrefs(k).size }).to all(be_positive)
  end

  it "keeps all previously existing navigation links present under their modules" do
    get menu_path
    # Finance, Inventory, Laundry — one card each; Attendance and Performance
    # live in the Employees module.
    expect(card_keys).to include("finance", "inventory", "laundry", "employees")

    get menu_section_path(:employees)
    expect(screen_hrefs).to include(attendance_records_path, performance_root_path,
                                    performance_observations_path, performance_reviews_path,
                                    performance_reports_path, admin_evaluation_templates_path,
                                    shift_assignments_path, admin_shifts_path, admin_shift_rule_profiles_path,
                                    admin_biometric_punch_logs_path)

    get menu_section_path(:laundry)
    expect(screen_hrefs).to include(laundry_root_path, laundry_towel_balances_path, laundry_towel_transfers_path,
                                    laundry_towel_adjustments_path, laundry_towel_types_path,
                                    laundry_reports_branch_consumption_path, laundry_reports_cost_summary_path)
    get menu_section_path(:finance)
    expect(screen_hrefs).to include(finance_root_path, finance_expenses_path, finance_custody_accounts_path,
                                    finance_reports_path, finance_daily_reconciliations_path)
    get menu_section_path(:inventory)
    expect(screen_hrefs).to include(inventory_root_path, inventory_products_path, inventory_warehouses_path,
                                    inventory_suppliers_path, inventory_goods_receipts_path, inventory_stock_issues_path,
                                    inventory_stock_transfers_path, inventory_stock_adjustments_path,
                                    inventory_stock_counts_path, inventory_reports_path)
  end

  it "hides a module entirely when the user has no access to it" do
    role = business.permission_roles.create!(name: "Zero Perms", permissions: [])
    no_access = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
    sign_in no_access

    get menu_path
    body = response.body
    expect(body).not_to include(%(href="#{laundry_root_path}"))
    expect(body).not_to include(I18n.t("nav.section_laundry"))
    expect(body).not_to include(laundry_towel_transfers_path)
    expect(body).not_to include(menu_section_path(:laundry))
  end

  it "shows only the authorized links in a visible module (no unauthorized links leak into the HTML)" do
    role = business.permission_roles.create!(name: "Laundry Viewer Only", permissions: %w[view_towel_balances])
    viewer = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
    sign_in viewer

    get menu_path
    expect(response.body).to include(%(href="#{menu_section_path(:laundry)}"))

    get menu_section_path(:laundry)
    body = response.body
    expect(body).to include(laundry_root_path, laundry_towel_balances_path)
    expect(body).not_to include(laundry_towel_types_path) # requires configure_towel_usage_expectations
  end

  it "shows Inventory as a single Menu card leading to its own screen" do
    get menu_path
    expect(card("inventory")["href"]).to eq(menu_section_path(:inventory))
    expect(card("inventory").text).to include(I18n.t("nav.inventory_workspace"))

    get inventory_stock_issues_path
    expect(bottom_active).to eq([ "bottom-nav-menu" ])
  end

  it "lists Performance as a nested group of Employees, under its own heading" do
    get menu_section_path(:employees)
    expect(response.body).not_to include(menu_section_path(:performance))
    group = html.at_css('[data-testid="menu-group-performance"]')
    expect(group["class"]).to include("app-menu__group--nested")
    expect(group.at_css(".app-menu__group-title").text.strip).to eq(I18n.t("nav.section_performance"))
    expect(group_hrefs("performance")).to include(performance_reviews_path)
  end

  it "works the same under the Arabic locale (RTL)" do
    super_admin.update!(preferred_locale: "ar")
    get menu_section_path(:employees)
    body = response.body

    expect(body).to include('dir="rtl"')
    group = html.at_css('[data-testid="menu-group-performance"]')
    expect(group.at_css(".app-menu__group-title").text).to include(I18n.t("nav.section_performance", locale: :ar))
    dashboard = group.at_css(%(a[href="#{performance_root_path}"]))
    expect(dashboard.text).to include(I18n.t("nav.performance_dashboard", locale: :ar))
    expect(html.at_css('[data-testid="menu-back"] .visually-hidden').text.strip)
      .to eq(I18n.t("mobile_menu.back_to_menu", locale: :ar))
  end

  it "renders correctly under English (LTR) with the same component, no duplicated markup" do
    super_admin.update!(preferred_locale: "en")
    get menu_section_path(:employees)
    body = response.body

    expect(body).to include('dir="ltr"')
    # Each group appears exactly once per render.
    expect(body.scan(%(data-testid="menu-group-performance")).length).to eq(1)
    expect(body.scan(%(data-testid="menu-section-employees")).length).to eq(1)
  end

  describe "Menu structure" do
    it "orders the modules by workflow with the expected labels" do
      get menu_path
      expect(card_keys).to eq(%w[employees finance inventory laundry administration])
      expect(html.css(".app-menu__card-label").map { |n| n.text.strip })
        .to eq([ I18n.t("nav.section_employees"), I18n.t("nav.section_finance"), I18n.t("nav.inventory_workspace"),
                 I18n.t("nav.section_laundry"), I18n.t("nav.section_administration") ])
      # Home is the bottom bar's own destination, never a Menu card.
      expect(card_keys).not_to include("home")
      expect(html.at_css('[data-testid="bottom-nav-home"]')["href"]).to eq(root_path)
    end

    it "opens a screen for a multi-page module; a one-page module's card leads straight to its page" do
      get menu_path
      expect(card("employees")["href"]).to eq(menu_section_path(:employees))

      sign_in user_with(:view_requests)
      get menu_path
      requests = html.at_css('[data-testid="menu-grid"] a')
      expect(requests["href"]).to eq(employee_requests_path)
      expect(requests.text.strip).to eq(I18n.t("nav.requests"))
      get menu_section_path(:employees)
      expect(response).to have_http_status(:not_found)
    end

    it "puts each page in its module, in order, with Attendance & Performance nested in Employees" do
      get menu_section_path(:employees)
      expect(group_hrefs("main")).to eq([ admin_users_path, employee_data_requests_path, admin_registration_requests_path,
                                          admin_employee_obligations_path, payroll_periods_path,
                                          adjustments_path, employee_requests_path ])
      expect(group_hrefs("attendance")).to eq([ attendance_records_path, shift_assignments_path, admin_shifts_path,
                                                admin_shift_rule_profiles_path, holidays_path,
                                                admin_biometric_punch_logs_path ])
      expect(group_hrefs("performance")).to eq([ performance_root_path, performance_observations_path,
                                                 performance_reviews_path, performance_reports_path,
                                                 admin_evaluation_templates_path ])
      expect(html.css(".app-menu__group--nested .app-menu__group-title").map { |h| h.text.strip })
        .to eq([ I18n.t("nav.section_attendance_shifts"), I18n.t("nav.section_performance") ])
      # Home is one link (the bottom bar): no separate Dashboard / Operations entries.
      expect(html.css("a.app-menu__row").map { |a| a.text.strip }).not_to include(I18n.t("nav.dashboard"))

      # Administration holds system configuration only; Audit failures is last.
      get menu_section_path(:administration)
      expect(screen_hrefs).to eq([ admin_branches_path, admin_biometric_devices_path,
                                   admin_permission_roles_path, admin_settings_path,
                                   admin_departments_path, admin_job_titles_path,
                                   audit_failures_path ])

      # Attendance & Shifts and Performance are not top-level modules.
      get menu_path
      expect(card_keys).not_to include("attendance", "performance")
      get menu_section_path(:attendance)
      expect(response).to have_http_status(:not_found)
    end

    it "groups a workspace's pages under the workspace's own headings" do
      get menu_section_path(:finance)
      expect(group_keys.first).to eq("main") # Overview, ungrouped
      expect(group_hrefs("main")).to eq([ finance_root_path ])
      expect(html.css(".app-menu__group-title").map { |h| h.text.strip })
        .to include(I18n.t("finance.workspace.groups.expenses"), I18n.t("finance.workspace.groups.cash"))
    end

    {
      inventory_purchase_requests_path: :inventory,
      finance_expenses_path:            :finance,
      laundry_towel_transfers_path:     :laundry
    }.each do |page, mod|
      it "on #{page} highlights Menu (the way in), and the section header leads back to the #{mod} screen" do
        get send(page)
        expect(bottom_active).to eq([ "bottom-nav-menu" ])
        expect(html.at_css('[data-testid="ws-back"]')["href"]).to eq(menu_section_path(mod))
      end
    end

    {
      admin_shifts_path:               "attendance",
      admin_biometric_punch_logs_path: "attendance",
      performance_observations_path:   "performance",
      admin_evaluation_templates_path: "performance"
    }.each do |page, group|
      it "on #{page} titles the page with the nested #{group} group and leads back to the Employees screen" do
        get send(page)
        title = group == "attendance" ? I18n.t("nav.section_attendance_shifts") : I18n.t("nav.section_performance")
        expect(html.at_css('[data-testid="ws-mobile-title"]').text.strip).to eq(title)
        expect(html.at_css('[data-testid="ws-back"]')["href"]).to eq(menu_section_path(:employees))
      end
    end

    it "on a deep page (new shift) the section header leads back to its section" do
      get new_admin_shift_path
      back = html.at_css('[data-testid="ws-back"]')
      expect(back["href"]).to eq(admin_shifts_path)
      expect(back.text.strip).to eq(I18n.t("nav.shift_types"))
    end

    it "highlights the bottom bar's own item on its pages, not Menu" do
      get attendance_records_path
      expect(bottom_active).to eq([ "bottom-nav-attendance" ])
      get employee_requests_path
      expect(bottom_active).to eq([ "bottom-nav-requests" ])
      get adjustments_path
      expect(bottom_active).to eq([ "bottom-nav-adjustments" ])
      get root_path
      expect(bottom_active).to eq([ "bottom-nav-home" ])
      get menu_path
      expect(bottom_active).to eq([ "bottom-nav-menu" ])
      expect(html.at_css('[data-testid="bottom-nav-menu"]')["aria-current"]).to eq("page")
    end

    it "after permission filtering: hides empty modules and leads a one-page module straight to its page" do
      sign_in user_with(:view_payroll)
      get menu_path
      expect(card_keys).to eq(%w[employees])
      expect(card("employees")["href"]).to eq(payroll_periods_path)
      expect(card("employees").text.strip).to eq(I18n.t("nav.payroll"))
    end

    it "keeps a filtered module's screen while two or more of its pages remain" do
      # manage_branches is the user's only Administration permission. (manage_settings
      # would now show two pages — Settings and Job Titles, see JobTitlePolicy#index?.)
      sign_in user_with(:view_employees, :manage_obligations, :manage_branches)
      get menu_path
      expect(card("employees")["href"]).to eq(menu_section_path(:employees))
      # …while Administration, down to one visible page for this user, leads straight to it.
      expect(card("administration")["href"]).to eq(admin_branches_path)

      get menu_section_path(:employees)
      expect(screen_hrefs).to eq([ admin_users_path, admin_employee_obligations_path ])
      get menu_section_path(:administration)
      expect(response).to have_http_status(:not_found)
    end
  end

  it "Super Admin continues to see every module and every link inside them" do
    get menu_path
    expect(card_keys).to eq(%w[employees finance inventory laundry administration])
    expect(response.body).to include(I18n.t("nav.section_administration"))
  end
end
