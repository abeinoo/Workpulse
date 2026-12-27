require "rails_helper"

# Admin account invitations on the employee details page (owner-approved 2026-12-27).
RSpec.describe "Admin account invitations", type: :request do
  let(:business) { create(:business, phone_country: "EG") }
  let(:owner) { create(:user, :owner, business: business) }
  let!(:pending) do
    create(:user, :unregistered, business: business, first_name: "Mona", phone_number: "01012345678",
                                 email: "mona@example.com", preferred_locale: "ar")
  end

  def issued_token = Rack::Utils.parse_query(URI(Nokogiri::HTML(response.body).at_css("#account-invitation-link")["value"]).query)["invitation"]

  it "shows the invitation box on a pending employee's page" do
    sign_in owner
    get admin_user_path(pending)
    expect(response.body).to include('id="account-invitation"', I18n.t("account_invitations.admin.issue"))
  end

  it "issues a link shown once, with a copy button and a WhatsApp message to the stored number" do
    sign_in owner
    post admin_user_account_invitation_path(pending), headers: { "Host" => "evil.example.net" }

    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
    link = Nokogiri::HTML(response.body).at_css("#account-invitation-link")["value"]
    expect(link).to start_with("http://app.test/activate?invitation=")
    expect(link).not_to include("evil.example.net")
    token = issued_token
    expect(AccountInvitation.find_by_token(token).user).to eq(pending)

    whatsapp = Nokogiri::HTML(response.body).css("a").map { |a| a["href"] }.find { |href| href.start_with?("https://wa.me/") }
    expect(whatsapp).to start_with("https://wa.me/201012345678?text=")
    message = Rack::Utils.unescape(whatsapp.split("text=", 2).last)
    expect(message).to include(link, "Mona", business.name, "عصب") # the employee's language (ar)

    expect(flash).to be_empty
    get admin_user_path(pending)
    expect(response.body).not_to include(token)
    expect(response.body).to include(I18n.t("account_invitations.admin.state.issued"))
  end

  it "keeps the token out of the logged parameters and the audit log" do
    sign_in owner
    post admin_user_account_invitation_path(pending)
    expect(AuditLog.all.map { |log| log.attributes.to_json }.join).not_to include(issued_token)
  end

  it "offers no WhatsApp link when the stored number can't be read internationally" do
    sign_in owner
    pending.update_columns(phone_number: "12")
    post admin_user_account_invitation_path(pending)
    expect(response.body).not_to include("https://wa.me/")
    expect(response.body).to include(ERB::Util.html_escape(I18n.t("account_invitations.admin.whatsapp_unavailable", locale: :en)))
  end

  it "revokes the open invitation" do
    sign_in owner
    post admin_user_account_invitation_path(pending)
    token = issued_token
    delete admin_user_account_invitation_path(pending)
    expect(response).to redirect_to(admin_user_path(pending))
    expect(AccountInvitation.find_by_token(token).revoke_reason).to eq("revoked")
  end

  it "shows no invitation action for a registered employee and refuses to issue one" do
    registered = create(:user, business: business, password: "secret-pass-1", password_confirmation: "secret-pass-1")
    sign_in owner
    get admin_user_path(registered)
    expect(response.body).not_to include('id="account-invitation"')
    post admin_user_account_invitation_path(registered)
    expect(AccountInvitation.count).to eq(0)
  end

  it "refuses an employee of another business" do
    sign_in owner
    foreign = create(:user, :unregistered)
    post admin_user_account_invitation_path(foreign)
    expect(response).to have_http_status(:not_found).or redirect_to(root_path)
    expect(AccountInvitation.count).to eq(0)
  end

  it "refuses a viewer without manage_employees" do
    viewer_role = create(:permission_role, business: business, permissions: %w[view_employees],
                                           permission_scopes: { "view_employees" => "all_branches" })
    viewer = create(:user, business: business, permission_role: viewer_role)
    sign_in viewer
    get admin_user_path(pending)
    expect(response.body).not_to include('id="account-invitation"')
    post admin_user_account_invitation_path(pending)
    expect(response).not_to have_http_status(:ok)
    expect(AccountInvitation.count).to eq(0)
  end

  it "requires sign-in" do
    post admin_user_account_invitation_path(pending)
    expect(response).to redirect_to(new_user_session_path)
    expect(AccountInvitation.count).to eq(0)
  end
end
