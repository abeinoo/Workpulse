require "rails_helper"

# Mobile app navigation (2026-12-06): below 1024px there is no drawer and no
# global top bar. The bottom bar's grid icon opens the Menu (/menu) — never
# Home — one card per module the user can open, plus the account actions the
# desktop top bar's user menu holds. A module with several pages opens its
# own Menu screen (/menu/:section). Everything is navigation only: the cards
# and rows come from MainNavHelper, and each destination keeps its own
# authorization.
RSpec.describe "Mobile app menu", type: :request do
  let(:business) { create(:business) }
  let(:owner)    { create(:user, :owner, business: business) }

  def html = Nokogiri::HTML(response.body)
  def cards = html.css('[data-testid="menu-grid"] a.app-menu__card')

  def user_with(*perms, workspace: "management")
    role = business.permission_roles.create!(name: "R-#{SecureRandom.hex(3)}", permissions: perms.map(&:to_s),
                                             workspace: workspace)
    create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }
  end

  it "requires sign-in" do
    get menu_path
    expect(response).to redirect_to(new_user_session_path)
    get menu_section_path(:employees)
    expect(response).to redirect_to(new_user_session_path)
  end

  describe "Menu screen" do
    before { sign_in owner }

    it "is its own destination, separate from Home" do
      get menu_path
      expect(response).to have_http_status(:ok)
      expect(html.at_css('[data-testid="app-menu"]')).to be_present
      expect(html.at_css(".dashboard-compose")).to be_nil
      expect(html.at_css("h1.app-menu__title").text.strip).to eq(I18n.t("mobile_menu.title"))
      expect(html.at_css("title").text).to eq(I18n.t("mobile_menu.title"))

      get root_path
      expect(html.at_css('[data-testid="app-menu"]')).to be_nil
      expect(html.at_css(".dashboard-compose")).to be_present
    end

    it "renders the modules as a card grid: icon + label per card, labelled navigation" do
      get menu_path
      grid = html.at_css('[data-testid="menu-grid"]')
      expect(grid.name).to eq("ul")
      expect(grid.parent.name).to eq("nav")
      expect(grid.parent["aria-label"]).to eq(I18n.t("mobile_menu.modules_label"))
      expect(cards.size).to eq(5)
      cards.each do |card|
        expect(card.at_css(".app-menu__card-icon svg[aria-hidden='true']")).to be_present
        expect(card.at_css(".app-menu__card-label").text.strip).to be_present
      end
    end

    it "holds the account actions of the desktop user menu" do
      get menu_path
      account = html.at_css('[data-testid="menu-account"]')
      expect(account["id"]).to eq("account")
      expect(account.at_css(".app-menu__profile-name").text.strip).to eq(owner.full_name)
      expect(account.at_css(".lang-switcher")).to be_present
      expect(account.at_css('[data-controller="theme"]')).to be_present
      expect(account.at_css("a[href='#{edit_profile_password_path}']")).to be_present
      expect(account.at_css("a[href='#{destroy_user_session_path}'][data-turbo-method='delete']")).to be_present
    end

    it "carries the compact identity row, whose avatar opens the account actions" do
      get menu_path
      bar = html.at_css('[data-testid="mobile-appbar"]')
      expect(bar.at_css("a.mobile-appbar__brand")["href"]).to eq(root_path)
      account = bar.at_css('[data-testid="mobile-appbar-account"]')
      expect(account["href"]).to eq("#{menu_path}#account")
      expect(account["aria-label"]).to eq(I18n.t("mobile_menu.account_label", name: owner.full_name))
    end
  end

  describe "module screens" do
    before { sign_in owner }

    it "lists a module's pages as labelled rows with a back control to the Menu" do
      get menu_section_path(:inventory)
      expect(response).to have_http_status(:ok)
      expect(html.at_css('[data-testid="menu-back"]')["href"]).to eq(menu_path)
      rows = html.css("a.app-menu__row")
      expect(rows.map { |a| a["href"] }).to include(inventory_products_path, inventory_warehouses_path,
                                                     inventory_stock_transfers_path, inventory_stock_counts_path)
      rows.each { |row| expect(row.at_css(".app-menu__row-label").text.strip).to be_present }
    end

    it "is not found for an unknown module, or one only reachable as a nested group" do
      get menu_path # stores the session cookie (a 404 response does not)
      %w[nope attendance performance home].each do |key|
        get menu_section_path(key)
        expect(response).to have_http_status(:not_found), key
      end
    end
  end

  describe "permission-based visibility" do
    it "does not expose a module the user cannot open, even by direct URL" do
      sign_in user_with(:view_payroll)
      get menu_path # stores the session cookie (a 404 response does not)
      expect(response.body).not_to include(finance_root_path, menu_section_path(:finance), admin_settings_path)
      get menu_section_path(:finance)
      expect(response).to have_http_status(:not_found)
      get menu_section_path(:administration)
      expect(response).to have_http_status(:not_found)
    end

    it "leaves each destination's own authorization in place" do
      sign_in user_with(:view_payroll)
      get finance_expenses_path
      expect(response).not_to have_http_status(:ok)
    end

    it "gives staff their own entries (no management modules), never a Home card" do
      staff = user_with(:view_monthly_reviews, workspace: "employee")
      sign_in staff
      get menu_path
      expect(cards.map { |a| a["href"] })
        .to eq([ attendance_records_path, shift_assignments_path, employee_requests_path, adjustments_path,
                 performance_reviews_path ])
      expect(cards.map { |a| a["href"] }).not_to include(root_path)
      get menu_section_path(:employees)
      expect(response).to have_http_status(:not_found)
    end

    it "shows a user with no navigation permissions an empty module list but the account actions" do
      sign_in user_with
      get menu_path
      expect(response).to have_http_status(:ok)
      expect(html.at_css('[data-testid="menu-account"] a[href="' + destroy_user_session_path + '"]')).to be_present
    end
  end

  describe "the desktop chrome stays as it was" do
    before { sign_in owner }

    it "keeps the top bar (breadcrumb + user menu) and the icon rail in every page" do
      get inventory_stock_issues_path
      expect(html.at_css('[data-testid="app-topbar"] .ws__crumbs')).to be_present
      expect(html.at_css('[data-testid="app-topbar"] [data-testid="user-menu"]')).to be_present
      expect(html.at_css('[data-testid="app-rail"]')).to be_present
    end
  end

  describe "locales" do
    it "renders the Menu in Arabic, right-to-left" do
      owner.update!(preferred_locale: "ar")
      sign_in owner
      get menu_path
      expect(response.body).to include('dir="rtl"')
      expect(html.at_css("h1.app-menu__title").text.strip).to eq("القائمة")
      expect(html.css(".app-menu__card-label").map { |n| n.text.strip }).to include(I18n.t("nav.section_employees", locale: :ar))
      expect(html.at_css('[data-testid="bottom-nav-menu"]')["aria-label"]).to eq("القائمة")
    end

    it "renders the Menu in English, left-to-right" do
      owner.update!(preferred_locale: "en")
      sign_in owner
      get menu_path
      expect(response.body).to include('dir="ltr"')
      expect(html.at_css("h1.app-menu__title").text.strip).to eq("Menu")
    end

    it "has every mobile_menu key in both languages" do
      en = I18n.t("mobile_menu", locale: :en)
      ar = I18n.t("mobile_menu", locale: :ar)
      expect(ar.keys).to match_array(en.keys)
      expect(ar.values).to all(be_present)
    end
  end
end
