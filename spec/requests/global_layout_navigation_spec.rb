require "rails_helper"

# Global layout (PR 1, 2026-12-05): icon rail + secondary navigation + fixed
# top bar (desktop), and — since 2026-12-06, replacing the labelled drawer
# below 1024px — the bottom bar's Menu screens, all rendered from
# MainNavHelper / WorkspaceHelper.
# These pin the contract the CSS and Stimulus controllers build on; the
# permission checks themselves are covered by the sidebar / workspace specs.
RSpec.describe "Global layout navigation", type: :request do
  let(:business)    { create(:business) }
  let(:super_admin) { create(:user, :super_admin, business: business) }

  def user_with(*permissions, workspace: "management")
    role = business.permission_roles.create!(name: "Role #{SecureRandom.hex(3)}", permissions: permissions.map(&:to_s),
                                             workspace: workspace)
    create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
  end

  def doc = Nokogiri::HTML(response.body)
  def rail_items   = doc.css(".app-rail a.app-rail__item")
  def rail_keys    = rail_items.map { |a| a["data-testid"].delete_prefix("rail-") }
  def rail_active  = doc.css(".app-rail a.app-rail__item.is-active")
  def ws_rail_hrefs = doc.css(".ws__rail a.ws__rail-item").map { |a| a["href"] }
  # The section's own links, without those of its nested groups.
  def ws_rail_own_hrefs = doc.css(".ws__rail > .ws__rail-group a.ws__rail-item").map { |a| a["href"] }

  describe "icon rail" do
    before { sign_in super_admin }

    it "shows one icon per top-level section, in workflow order" do
      get root_path
      # Attendance & Shifts and Performance are nested in Employees, not top-level.
      expect(rail_keys).to eq(%w[home employees finance inventory laundry administration])
    end

    it "labels every icon for assistive technology and the tooltip" do
      get root_path
      rail_items.each do |item|
        label = item["data-tooltip-label"]
        expect(label).to be_present
        expect(item.at_css(".visually-hidden").text.strip).to eq(label)
        expect(item.at_css("svg")["aria-hidden"]).to eq("true")
      end
      expect(doc.at_css(".app-rail")["data-controller"]).to eq("nav-tooltip")
      expect(doc.at_css(".app-rail__tooltip")["aria-hidden"]).to eq("true")
    end

    it "links only to destinations the mobile Menu (or the bottom bar's Home) offers (same permission source)" do
      get root_path
      rail_hrefs = rail_items.map { |a| a["href"] }
      expect(rail_hrefs - main_nav_hrefs - [ root_path ]).to be_empty
    end

    it "marks the current section active, with aria-current" do
      get inventory_products_path
      expect(rail_active.map { |a| a["data-testid"] }).to eq([ "rail-inventory" ])
      expect(rail_active.first["aria-current"]).to eq("page")

      get payroll_periods_path
      expect(rail_active.map { |a| a["data-testid"] }).to eq([ "rail-employees" ])

      # Pages of the nested Attendance & Shifts and Performance groups.
      [ attendance_records_path, admin_shifts_path, holidays_path, performance_root_path,
        performance_reviews_path, admin_evaluation_templates_path ].each do |path|
        get path
        expect(rail_active.map { |a| a["data-testid"] }).to eq([ "rail-employees" ]), path
      end

      get admin_branches_path
      expect(rail_active.map { |a| a["data-testid"] }).to eq([ "rail-administration" ])

      get root_path
      expect(rail_active.map { |a| a["data-testid"] }).to eq([ "rail-home" ])
    end

    it "shows a limited manager only what they can open" do
      sign_in user_with(:view_payroll)
      get root_path
      expect(rail_keys).to eq(%w[home employees])
      expect(doc.at_css('[data-testid="rail-employees"]')["href"]).to eq(payroll_periods_path)
    end

    it "opens Employees on the first nested section when the user has no other Employees page" do
      sign_in user_with(:view_shifts, :assign_shifts)
      get root_path
      expect(rail_keys).to eq(%w[home employees])
      expect(doc.at_css('[data-testid="rail-employees"]')["href"]).to eq(shift_assignments_path)
    end

    it "gives staff their own flat entries" do
      staff = user_with(:view_monthly_reviews, workspace: "employee")
      sign_in staff
      get root_path
      expect(rail_keys).to eq(%w[home my_attendance my_shifts requests pay_adjustments my_reviews])
      rail_hrefs = rail_items.map { |a| a["href"] }
      # Home is the bottom bar's own destination, never a Menu card.
      expect(rail_hrefs).to match_array(main_nav_hrefs + [ root_path ])
    end
  end

  describe "secondary navigation for Employees and Administration" do
    before { sign_in super_admin }

    it "lists the Employees links beside an Employees page, with the active one marked" do
      get payroll_periods_path
      expect(doc.at_css(".ws.ws--employees")).to be_present
      expect(ws_rail_own_hrefs).to eq([ admin_users_path, employee_data_requests_path, admin_registration_requests_path,
                                        admin_employee_obligations_path,
                                        payroll_periods_path, adjustments_path, employee_requests_path ])
      # Attendance & Shifts and Performance follow as nested groups, collapsed
      # while the page is outside them.
      nested = doc.css(".ws__rail > details.ws__rail-sub")
      expect(nested.map { |d| d["data-testid"] }).to eq(%w[secondary-nav-group-attendance secondary-nav-group-performance])
      expect(nested.map { |d| d["open"] }).to all(be_nil)
      expect(doc.css(".ws__rail a.is-active").map { |a| a["href"] }).to eq([ payroll_periods_path ])
      expect(doc.at_css(".ws__rail-title").text).to eq(I18n.t("nav.section_employees"))
    end

    it "lists the Administration links beside an Administration page" do
      get admin_settings_path
      expect(doc.at_css(".ws.ws--administration")).to be_present
      expect(ws_rail_hrefs).to include(admin_branches_path, admin_permission_roles_path, admin_settings_path, audit_failures_path)
      expect(doc.css(".ws__rail a.is-active").map { |a| a["href"] }).to eq([ admin_settings_path ])
    end

    it "keeps the Employees links and nested groups in step with the Employees Menu screen" do
      [ payroll_periods_path, admin_shifts_path, performance_reviews_path ].each do |path|
        get path
        rail = ws_rail_hrefs
        get menu_section_path(:employees)
        expect(rail).to eq(doc.css("a.app-menu__row").map { |a| a["href"] }), path
      end
    end

    it "offers only the links the user can open" do
      sign_in user_with(:view_payroll, :view_adjustments)
      get adjustments_path
      expect(ws_rail_hrefs).to eq([ payroll_periods_path, adjustments_path ])
    end

    it "is not shown on pages outside any section" do
      get root_path
      expect(doc.at_css(".ws")).to be_nil
      expect(doc.at_css(".app-shell.has-secondary-nav")).to be_nil
    end

    it "keeps staff pages unwrapped" do
      sign_in user_with(:view_payroll, workspace: "employee")
      get payroll_periods_path
      expect(doc.at_css(".ws")).to be_nil
    end
  end

  describe "secondary navigation collapse control" do
    before { sign_in super_admin }

    it "renders one toggle bound to the rail, expanded by default" do
      get inventory_products_path
      expect(doc.at_css(".app-shell.has-secondary-nav")).to be_present
      rail   = doc.at_css("nav.ws__rail")
      toggle = doc.at_css('[data-testid="secondary-nav-toggle"]')
      expect(toggle["aria-controls"]).to eq(rail["id"])
      expect(toggle["aria-expanded"]).to eq("true")
      expect(toggle["data-action"]).to eq("click->secondary-nav#toggle")
      expect(toggle["data-collapse-label"]).to eq(I18n.t("nav.collapse_secondary_nav", name: I18n.t("nav.inventory_workspace")))
      expect(toggle["data-expand-label"]).to eq(I18n.t("nav.expand_secondary_nav", name: I18n.t("nav.inventory_workspace")))
      # The toggle sits outside the rail so it stays reachable when the rail is hidden.
      expect(rail.at_css('[data-testid="secondary-nav-toggle"]')).to be_nil
    end

    it "applies the remembered state before first paint" do
      get inventory_products_path
      head = doc.at_css("head").to_html
      expect(head).to include('localStorage.getItem("secondaryNav") === "collapsed"')
      expect(head).to include('classList.add("secondary-nav-collapsed")')
    end

    it "is translated under RTL" do
      super_admin.update!(preferred_locale: "ar")
      get inventory_products_path(locale: :ar)
      expect(response.body).to include('dir="rtl"')
      toggle = doc.at_css('[data-testid="secondary-nav-toggle"]')
      expect(toggle["aria-label"]).to eq(I18n.t("nav.collapse_secondary_nav", name: I18n.t("nav.inventory_workspace", locale: :ar), locale: :ar))
      expect(doc.at_css(".app-rail")["aria-label"]).to eq(I18n.t("nav.main_navigation", locale: :ar))
    end
  end

  describe "top bar" do
    before { sign_in super_admin }

    it "opens the breadcrumb with the brand and completes it with the section" do
      get inventory_stock_issues_path
      crumbs = doc.css(".app-topbar .ws__crumbs li")
      expect(crumbs.first.at_css("a.app-topbar__brand")["href"]).to eq(root_path)
      expect(crumbs.map { |li| li.text.strip }).to eq([ "Work Pulse", I18n.t("nav.inventory_workspace"), I18n.t("nav.inventory_stock_issues") ])
    end

    it "shows only the brand outside any section" do
      get root_path
      expect(doc.css(".app-topbar .ws__crumbs li").size).to eq(1)
    end

    it "keeps every account action in the user menu" do
      get root_path
      menu = doc.at_css('[data-testid="user-menu"]')
      expect(menu.at_css(".user-menu__name").text.strip).to eq(super_admin.full_name)
      expect(menu.at_css(".lang-switcher")).to be_present
      expect(menu.at_css('[data-controller="theme"]')).to be_present
      expect(menu.at_css("a[href='#{edit_profile_password_path}']")).to be_present
      expect(menu.at_css("a[href='#{destroy_user_session_path}'][data-turbo-method='delete']")).to be_present
      trigger = menu.at_css(".user-menu__trigger")
      expect(trigger["aria-expanded"]).to eq("false")
      expect(trigger["aria-controls"]).to eq(menu.at_css(".user-menu__panel")["id"])
    end

    it "has no drawer or menu button: the bottom bar's grid icon opens the Menu instead" do
      get root_path
      expect(doc.at_css(".app-topbar button[data-action='click->sidebar#toggle']")).to be_nil
      expect(doc.at_css(".sidebar")).to be_nil
      expect(doc.at_css(".sidebar-overlay")).to be_nil
      expect(doc.at_css(".mobile-header")).to be_nil
      expect(doc.at_css('[data-testid="bottom-nav-menu"]')["href"]).to eq(menu_path)
    end
  end

  describe "icon registry" do
    it "never shadows a workspace icon" do
      expect(MainNavHelper::NAV_ICONS.keys & WorkspaceHelper::WORKSPACE_ICONS.keys).to be_empty
    end
  end
end
