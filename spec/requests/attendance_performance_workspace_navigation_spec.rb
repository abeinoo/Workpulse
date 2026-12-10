require "rails_helper"

# Attendance & Shifts and Performance keep their workspace definitions
# (WorkspaceHelper: sections, permission checks, active section), but they are
# not top-level sections: they are groups nested inside Employees — in the
# Employees Menu screen (mobile; it replaced the drawer on 2026-12-06) and in
# the Employees secondary navigation (no icon of their own in the rail). Attendance pages span the root and admin
# namespaces; Evaluation Templates keep their /admin URL.
RSpec.describe "Attendance & Performance workspace navigation", type: :request do
  let(:business)    { create(:business) }
  let(:super_admin) { create(:user, :super_admin, business: business) }

  def user_with(*permissions, workspace: "management")
    role = business.permission_roles.create!(name: "Role #{SecureRandom.hex(3)}", permissions: permissions.map(&:to_s),
                                             workspace: workspace)
    create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
  end

  def doc = Nokogiri::HTML(response.body)
  def rail_hrefs       = doc.css(".ws__rail a.ws__rail-item").map { |a| a["href"] }
  def tab_hrefs        = doc.css(".ws__tabs a.ws__tab").map { |a| a["href"] }
  def more_hrefs       = doc.css(".ws__more-menu a.ws__more-item").map { |a| a["href"] }
  def active_rail_href = doc.css(".ws__rail a.is-active").map { |a| a["href"] }
  # The Employees Menu screen (mobile): the nested group for +key+ on it.
  def subgroup(key) = doc.at_css(%([data-testid="menu-section-employees"] [data-testid="menu-group-#{key}"]))
  def subgroup_hrefs(key) = subgroup(key).css("a.app-menu__row").map { |a| a["href"] }
  def bottom_active    = doc.css('[data-testid="bottom-nav"] a.is-active').map { |a| a["data-testid"] }
  def mobile_title     = doc.at_css('[data-testid="ws-mobile-title"]').text.strip
  def rail_group(key)  = doc.at_css(%(.ws__rail details.ws__rail-sub[data-testid="secondary-nav-group-#{key}"]))
  def crumbs           = doc.css(".app-topbar .ws__crumbs li").map { |li| li.text.strip }

  ATTENDANCE_PRIMARY = %i[attendance_records_path shift_assignments_path admin_shifts_path].freeze
  ATTENDANCE_MORE    = %i[admin_shift_rule_profiles_path holidays_path admin_biometric_punch_logs_path].freeze
  PERFORMANCE_PRIMARY = %i[performance_root_path performance_observations_path performance_reviews_path].freeze
  PERFORMANCE_MORE    = %i[performance_reports_path admin_evaluation_templates_path].freeze

  describe "for a user with full access" do
    before { sign_in super_admin }

    it "nests both as headed groups on the Employees Menu screen, each listing every section" do
      get menu_section_path(:employees)
      expect(subgroup_hrefs(:attendance)).to eq((ATTENDANCE_PRIMARY + ATTENDANCE_MORE).map { |p| send(p) })
      expect(subgroup_hrefs(:performance)).to eq((PERFORMANCE_PRIMARY + PERFORMANCE_MORE).map { |p| send(p) })
      # Each group is a labelled region with its own heading.
      %i[attendance performance].each do |key|
        heading = subgroup(key).at_css(".app-menu__group-title")
        expect(subgroup(key)["aria-labelledby"]).to eq(heading["id"])
        expect(subgroup(key)["class"]).to include("app-menu__group--nested")
      end
      expect(subgroup(:attendance).at_css(".app-menu__group-title").text).to include(I18n.t("nav.section_attendance_shifts"))
      expect(subgroup(:performance).at_css(".app-menu__group-title").text).to include(I18n.t("nav.section_performance"))
      # Not top-level anywhere: no Menu card or screen of their own, no rail icon.
      get root_path
      expect(doc.css('.app-rail [data-testid="rail-attendance"], .app-rail [data-testid="rail-performance"]')).to be_empty
      get menu_path
      expect(doc.css('[data-testid="menu-module-attendance"], [data-testid="menu-module-performance"]')).to be_empty
      # The general workspaces are unchanged: one card each, in order.
      expect(doc.css('[data-testid="menu-grid"] a').map { |a| a["href"] })
        .to include(menu_section_path(:finance), menu_section_path(:inventory), menu_section_path(:laundry))
      get menu_section_path(:attendance)
      expect(response).to have_http_status(:not_found)
    end

    EMPLOYEE_LINKS = %i[admin_users_path employee_data_requests_path admin_registration_requests_path
                        admin_employee_obligations_path
                        payroll_periods_path adjustments_path employee_requests_path].freeze
    ALL_NESTED     = (ATTENDANCE_PRIMARY + ATTENDANCE_MORE + PERFORMANCE_PRIMARY + PERFORMANCE_MORE).freeze

    {
      attendance:  [ ATTENDANCE_PRIMARY,  ATTENDANCE_MORE,  "nav.section_attendance_shifts", :performance ],
      performance: [ PERFORMANCE_PRIMARY, PERFORMANCE_MORE, "nav.section_performance",       :attendance ]
    }.each do |key, (primary, more, title_key, other)|
      describe "#{key} pages" do
        it "render inside the Employees navigation, with the #{key} group open and every section listed" do
          get send(primary.first)
          expect(response).to have_http_status(:ok)
          expect(doc.at_css(".ws.ws--employees .ws__title").text).to eq(I18n.t("nav.section_employees"))
          expect(doc.at_css(".ws--attendance, .ws--performance")).to be_nil
          # Rail: the Employees links, then both nested groups with every section.
          expect(rail_hrefs).to eq((EMPLOYEE_LINKS + ALL_NESTED).map { |p| send(p) })
          expect(rail_group(key)["open"]).not_to be_nil
          expect(rail_group(key).at_css("summary")["aria-expanded"]).to eq("true")
          expect(rail_group(key).at_css(".ws__rail-sub-title").text).to eq(I18n.t(title_key))
          expect(rail_group(key).css("a.ws__rail-item").map { |a| a["href"] }).to eq((primary + more).map { |p| send(p) })
          expect(rail_group(other)["open"]).to be_nil
          # Tab strip: the Employees links as tabs; the nested sections, under
          # their group headings, in the More menu.
          expect(tab_hrefs).to eq(EMPLOYEE_LINKS.map { |p| send(p) })
          expect(more_hrefs).to eq(ALL_NESTED.map { |p| send(p) })
          expect(doc.css(".ws__more-menu .ws__more-heading").map { |h| h.text.strip })
            .to eq([ I18n.t("nav.section_attendance_shifts"), I18n.t("nav.section_performance") ])
          # Breadcrumb: Employees › group › section.
          expect(crumbs[1, 2]).to eq([ I18n.t("nav.section_employees"), I18n.t(title_key) ])
        end

        it "open every section by its existing URL, with that section active in the rail and titled on mobile" do
          (primary + more).each do |path_helper|
            get send(path_helper)
            expect(response).to have_http_status(:ok), "#{path_helper} returned #{response.status}"
            expect(doc.at_css(".ws--employees .ws__content")).to be_present, "#{path_helper} is not in the Employees navigation"
            expect(active_rail_href).to eq([ send(path_helper) ]), "#{path_helper} is not the active section"
            # Mobile: the compact header names the nested group and leads back to the Employees screen;
            # the bottom bar highlights its own Attendance item, else Menu (the way in).
            expect(mobile_title).to eq(I18n.t(title_key))
            expect(doc.at_css('[data-testid="ws-back"]')["href"]).to eq(menu_section_path(:employees))
            expect(bottom_active).to eq([ path_helper == :attendance_records_path ? "bottom-nav-attendance" : "bottom-nav-menu" ])
            expect(rail_group(key)["open"]).not_to be_nil
            expect(doc.css(".app-rail a.is-active").map { |a| a["data-testid"] }).to eq([ "rail-employees" ])
          end
        end

        it "on a nested section, marks More active and names the section on it" do
          get send(more.first)
          button = doc.at_css(".ws__more-btn")
          expect(button["class"]).to include("is-active")
          expect(doc.css(".ws__tabs a.is-active")).to be_empty
          expect(button.at_css(".ws__more-label").text.strip).to eq(doc.at_css(".ws__more-menu a.is-active").text.strip)
        end
      end
    end

    it "maps attendance sub-pages to their section" do
      get new_admin_shift_path
      expect(active_rail_href).to eq([ admin_shifts_path ])
      get admin_shift_templates_path
      expect(active_rail_href).to eq([ shift_assignments_path ])
      get admin_attendance_records_path
      expect(active_rail_href).to eq([ attendance_records_path ])
    end

    it "maps performance sub-pages to their section" do
      get new_performance_observation_path
      expect(active_rail_href).to eq([ performance_observations_path ])
      get new_admin_evaluation_template_path
      expect(active_rail_href).to eq([ admin_evaluation_templates_path ])
      get performance_trend_report_path
      expect(active_rail_href).to eq([ performance_reports_path ])
    end

    it "leaves the rest of /admin outside the Attendance and Performance workspaces" do
      get admin_settings_path
      # Administration pages carry their own section navigation (MainNavHelper),
      # never a workspace's.
      expect(doc.at_css(".ws--attendance, .ws--performance")).to be_nil
      expect(doc.at_css(".ws.ws--administration")).to be_present
    end

    it "renders Arabic titles under RTL" do
      super_admin.update!(preferred_locale: "ar")
      get performance_reports_path(locale: :ar)
      expect(response.body).to include('dir="rtl"')
      expect(doc.at_css(".ws__title").text).to eq(I18n.t("nav.section_employees", locale: :ar))
      expect(rail_group(:performance).at_css(".ws__rail-sub-title").text).to eq(I18n.t("nav.section_performance", locale: :ar))
      expect(mobile_title).to eq(I18n.t("nav.section_performance", locale: :ar))
      expect(doc.at_css(".ws__more-label").text.strip).to eq(I18n.t("nav.performance_reports", locale: :ar))
      expect(crumbs[1, 3]).to eq([ I18n.t("nav.section_employees", locale: :ar), I18n.t("nav.section_performance", locale: :ar),
                                   I18n.t("nav.performance_reports", locale: :ar) ])
      get menu_section_path(:employees, locale: :ar)
      expect(subgroup(:performance).at_css(".app-menu__group-title").text).to include(I18n.t("nav.section_performance", locale: :ar))
      get admin_shifts_path(locale: :ar)
      expect(rail_group(:attendance)["open"]).not_to be_nil
      expect(rail_group(:attendance).at_css(".ws__rail-sub-title").text).to eq(I18n.t("nav.section_attendance_shifts", locale: :ar))
    end
  end

  describe "permission filtering" do
    it "shows a shift assigner only Shift Assignments, nested under Employees" do
      sign_in user_with(:view_shifts, :assign_shifts)
      # Their only Employees page: the Employees card leads straight to it.
      expect(main_nav_hrefs).to eq([ shift_assignments_path ])
      get menu_path
      card = doc.at_css('[data-testid="menu-module-employees"]')
      expect(card["href"]).to eq(shift_assignments_path)
      expect(card.text.strip).to eq(I18n.t("nav.shift_assignments"))
      expect(response.body).not_to include(performance_root_path, performance_reviews_path)

      get shift_assignments_path
      expect(rail_hrefs).to eq([ shift_assignments_path ])
      expect(mobile_title).to eq(I18n.t("nav.section_attendance_shifts"))
    end

    it "shows a monthly-review viewer only Monthly Reviews in Performance" do
      sign_in user_with(:view_monthly_reviews)
      get performance_reviews_path
      expect(rail_hrefs).to eq([ performance_reviews_path ])
      expect(mobile_title).to eq(I18n.t("nav.section_performance"))
      expect(main_nav_hrefs).to eq([ performance_reviews_path ])
    end

    it "shows Evaluation Templates only to users who manage them" do
      sign_in user_with(:view_performance_dashboard)
      get performance_root_path
      expect(rail_hrefs).to eq([ performance_root_path ])
      expect(response.body).not_to include(admin_evaluation_templates_path)
    end

    it "hides both groups from users who can open no page inside them" do
      sign_in user_with(:view_payroll)
      hrefs = main_nav_hrefs
      expect(hrefs).not_to include(attendance_records_path, performance_root_path)
      expect(doc.css(".app-menu__group--nested")).to be_empty
      get payroll_periods_path
      expect(doc.css(".ws__rail details.ws__rail-sub, .ws__more-heading")).to be_empty
    end

    it "keeps staff views unwrapped (My attendance / My reviews stay plain pages)" do
      staff = user_with(:view_monthly_reviews, workspace: "employee")
      sign_in staff
      get attendance_records_path
      expect(response).to have_http_status(:ok)
      expect(doc.at_css(".ws")).to be_nil
      get performance_reviews_path
      expect(doc.at_css(".ws")).to be_nil
    end
  end
end
