require "rails_helper"

# Mobile bottom navigation (2026-12-05): icons only, without Payroll and
# Administration. Since 2026-12-06 (no drawer below 1024px) the bar ends with
# a grid icon that opens the Menu screen, where those two stay reachable under
# their existing permissions; the remaining items keep their own checks.
RSpec.describe "Mobile bottom navigation", type: :request do
  let(:business) { create(:business) }

  def nav_for(user)
    sign_in user
    get root_path
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).at_css("[data-testid='bottom-nav']")
  end

  def hrefs(nav) = nav.css("a").map { |a| a["href"] }

  it "shows Home, Attendance, Requests, Adjustments and Menu to an owner, and never Payroll or Administration" do
    owner = create(:user, :owner, business: business)
    nav = nav_for(owner)

    expect(hrefs(nav)).to eq([ root_path, attendance_records_path, employee_requests_path, adjustments_path, menu_path ])
    expect(hrefs(nav)).not_to include(payroll_periods_path, admin_root_path)
  end

  it "renders icons with no text, each link named by its aria-label" do
    nav = nav_for(create(:user, :owner, business: business))

    expect(nav.text.strip).to eq("")
    expect(nav.css("span")).to be_empty
    expect(nav.css("a").map { |a| a["aria-label"] })
      .to eq([ I18n.t("nav.home"), I18n.t("nav.attendance"), I18n.t("nav.requests"), I18n.t("nav.adjustments"),
               I18n.t("mobile_menu.title") ])
    nav.css("a").each { |a| expect(a.at_css("svg[aria-hidden='true']")).to be_present }
  end

  it "marks the current page with is-active and aria-current" do
    nav = nav_for(create(:user, :owner, business: business))

    active = nav.css("a.is-active")
    expect(active.map { |a| a["href"] }).to eq([ root_path ])
    expect(active.first["aria-current"]).to eq("page")
    expect(nav.css("a[aria-current]").size).to eq(1)
  end

  it "keeps the Adjustments permission check: hidden without an adjustments permission" do
    role = create(:permission_role, business: business, permissions: %w[view_requests])
    nav = nav_for(create(:user, business: business, permission_role: role))

    expect(hrefs(nav)).to eq([ root_path, attendance_records_path, employee_requests_path, menu_path ])
  end

  it "keeps Payroll and Administration in the Menu for users who may open them" do
    role = create(:permission_role, business: business, permissions: %w[view_payroll manage_settings])
    user = create(:user, business: business, permission_role: role)
    nav = nav_for(user)

    expect(hrefs(nav)).not_to include(payroll_periods_path, admin_root_path)
    menu = main_nav_hrefs
    expect(menu).to include(payroll_periods_path)
    expect(menu).to include(admin_settings_path)
  end

  it "labels the icons in Arabic" do
    owner = create(:user, :owner, business: business, preferred_locale: "ar")
    nav = nav_for(owner)

    expect(nav.text.strip).to eq("")
    expect(nav.css("a").map { |a| a["aria-label"] })
      .to eq([ I18n.t("nav.home", locale: :ar), I18n.t("nav.attendance", locale: :ar),
               I18n.t("nav.requests", locale: :ar), I18n.t("nav.adjustments", locale: :ar),
               I18n.t("mobile_menu.title", locale: :ar) ])
  end
end
