require "rails_helper"

# Mobile bottom navigation (2026-12-05): icons only, without Payroll and
# Administration. Those two stay reachable from the menu drawer under their
# existing permissions; the remaining items keep their own permission checks.
RSpec.describe "Mobile bottom navigation", type: :request do
  let(:business) { create(:business) }

  def nav_for(user)
    sign_in user
    get root_path
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).at_css("[data-testid='bottom-nav']")
  end

  def hrefs(nav) = nav.css("a").map { |a| a["href"] }

  it "shows Home, Attendance, Requests and Adjustments to an owner, and never Payroll or Administration" do
    owner = create(:user, :owner, business: business)
    nav = nav_for(owner)

    expect(hrefs(nav)).to eq([ root_path, attendance_records_path, employee_requests_path, adjustments_path ])
    expect(hrefs(nav)).not_to include(payroll_periods_path, admin_root_path)
  end

  it "renders icons with no text, each link named by its aria-label" do
    nav = nav_for(create(:user, :owner, business: business))

    expect(nav.text.strip).to eq("")
    expect(nav.css("span")).to be_empty
    expect(nav.css("a").map { |a| a["aria-label"] })
      .to eq([ I18n.t("nav.home"), I18n.t("nav.attendance"), I18n.t("nav.requests"), I18n.t("nav.adjustments") ])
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

    expect(hrefs(nav)).to eq([ root_path, attendance_records_path, employee_requests_path ])
  end

  it "keeps Payroll and Administration in the drawer for users who may open them" do
    role = create(:permission_role, business: business, permissions: %w[view_payroll manage_settings])
    user = create(:user, business: business, permission_role: role)
    nav = nav_for(user)
    doc = Nokogiri::HTML(response.body)

    expect(hrefs(nav)).not_to include(payroll_periods_path, admin_root_path)
    expect(doc.at_css(".sidebar a[href='#{payroll_periods_path}']")).to be_present
    expect(doc.at_css(".sidebar a[href='#{admin_settings_path}']")).to be_present
  end

  it "labels the icons in Arabic" do
    owner = create(:user, :owner, business: business, preferred_locale: "ar")
    nav = nav_for(owner)

    expect(nav.text.strip).to eq("")
    expect(nav.css("a").map { |a| a["aria-label"] })
      .to eq([ I18n.t("nav.home", locale: :ar), I18n.t("nav.attendance", locale: :ar),
               I18n.t("nav.requests", locale: :ar), I18n.t("nav.adjustments", locale: :ar) ])
  end
end
