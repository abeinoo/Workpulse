require "rails_helper"

# "Employee Join Requests" on the business settings page (2026-12-28).
RSpec.describe "Admin employee join requests setting", type: :request do
  let(:business) { create(:business, phone_country: "EG") }
  let(:owner) do
    create(:user, :owner, business: business).tap { |user| business.update!(owner_id: user.id) }
  end

  def card = Nokogiri::HTML(response.body).at_css('[data-testid="join-request-setting"]')
  def switch = card.at_css("input#join_request_setting_accepting[type=checkbox]")
  def status_text = card.at_css('[data-testid="join-request-setting-status"]').text.squish

  def save(accepting, return_to: "settings")
    patch admin_join_request_setting_path, params: { join_request_setting: { accepting: accepting }, return_to: return_to }
  end

  it "shows the section on Settings with an accessible switch, off by default, and no OTP setting" do
    sign_in owner
    get admin_settings_path

    expect(response).to have_http_status(:ok)
    expect(card.at_css("h2").text).to eq("Employee Join Requests")
    expect(card.text).to include("Control whether employees can find your business and submit requests to join your team.")
    expect(switch["role"]).to eq("switch")
    expect(switch["checked"]).to be_nil
    expect(card.at_css("label[for=join_request_setting_accepting]").text.squish).to eq("Accept Employee Join Requests")
    expect(switch["aria-describedby"]).to include("join-request-setting-status")
    expect(status_text).to eq("Not accepting requests")
    expect(card.text.downcase).not_to include("otp", "whatsapp", "registration flow")
  end

  it "lets the owner turn it on and off, with clear feedback after saving" do
    sign_in owner

    save("1")
    expect(response).to redirect_to(admin_settings_path)
    expect(flash[:notice]).to eq(I18n.t("join_request_settings.saved_on"))
    expect(business.reload.accepts_join_requests?).to be(true)
    follow_redirect!
    expect(switch["checked"]).to eq("checked")
    expect(status_text).to eq("Accepting requests")

    save("0")
    expect(flash[:notice]).to eq(I18n.t("join_request_settings.saved_off"))
    expect(business.reload.accepts_join_requests?).to be(false)
  end

  it "speaks Arabic for an Arabic-speaking owner" do
    owner.update!(preferred_locale: "ar")
    sign_in owner
    get admin_settings_path

    expect(card.at_css("h2").text).to eq("طلبات انضمام الموظفين")
    expect(card.at_css("label[for=join_request_setting_accepting]").text.squish).to eq("قبول طلبات انضمام الموظفين")
    expect(status_text).to eq("لا تقبل الطلبات")

    save("1")
    expect(flash[:notice]).to eq(I18n.t("join_request_settings.saved_on", locale: :ar))
  end

  it "is offered to an administrator with the registration link rights, on the registration link page" do
    admin = registration_reviewer(business)
    sign_in admin
    get admin_registration_link_path
    expect(card).to be_present

    save("1", return_to: "registration_link")
    expect(response).to redirect_to(admin_registration_link_path)
    expect(business.reload.accepts_join_requests?).to be(true)
  end

  it "neither shows nor accepts the change for an employee without those rights" do
    settings_admin = create(:user, business: business,
                                   permission_role: create(:permission_role, business: business, permissions: %w[manage_settings]))
    sign_in settings_admin
    get admin_settings_path
    expect(response).to have_http_status(:ok)
    expect(card).to be_nil

    save("1")
    expect(response).to redirect_to(root_path)
    expect(business.reload.accepts_join_requests?).to be(false)
  end

  it "refuses an anonymous change" do
    save("1")
    expect(business.reload.accepts_join_requests?).to be(false)
  end

  it "keeps the main settings form working without touching the setting" do
    sign_in owner
    save("1")
    patch admin_settings_path, params: { business: { finance_overdue_days: 11, settings: { "accept_join_requests" => false } } }
    expect(business.reload.finance_overdue_days).to eq(11)
    expect(business.accepts_join_requests?).to be(true)
  end
end
