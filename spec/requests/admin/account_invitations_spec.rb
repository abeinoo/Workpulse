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

  describe "employee page states (UX 2026-12-27)" do
    def box = Nokogiri::HTML(response.body).at_css("#account-invitation")
    def box_text = box.text.squish
    def box_buttons = box.css("button, input[type=submit]").map { |b| (b["value"] || b.text).squish }

    it "pending, no invitation: offers Generate invitation link only" do
      sign_in owner
      get admin_user_path(pending)
      expect(box_text).to include(I18n.t("account_invitations.admin.none"))
      expect(box_buttons).to eq([ I18n.t("account_invitations.admin.issue") ])
      expect(box_text).not_to include(I18n.t("account_invitations.admin.reissue_hint"))
    end

    it "pending with an unused invitation: shows its state and expiry and offers Generate a new link & Copy (never the old link)" do
      sign_in owner
      post admin_user_account_invitation_path(pending)
      token = issued_token
      invitation = AccountInvitation.find_by_token(token)

      get admin_user_path(pending)
      expect(box_text).to include(I18n.t("account_invitations.admin.state.issued"),
                                  I18n.t("account_invitations.admin.expires",
                                         time: I18n.l(invitation.expires_at.in_time_zone(business.timezone), format: :long)),
                                  I18n.t("account_invitations.admin.reissue_hint"))
      expect(box_buttons).to eq([ I18n.t("account_invitations.admin.reissue"), I18n.t("account_invitations.admin.revoke") ])
      expect(I18n.t("account_invitations.admin.reissue")).to eq("Generate a new link & Copy")
      expect(response.body).not_to include(token)
      expect(box.at_css("#account-invitation-link")).to be_nil
    end

    it "generating a replacement revokes the previous link, shows the new one once and says the old one no longer works" do
      sign_in owner
      post admin_user_account_invitation_path(pending)
      first_page = Nokogiri::HTML(response.body)
      expect(first_page.at_css("#account-invitation-replaced")).to be_nil
      old_token = issued_token

      post admin_user_account_invitation_path(pending)
      expect(response).to have_http_status(:ok)
      new_token = issued_token
      page = Nokogiri::HTML(response.body)

      expect(new_token).not_to eq(old_token)
      expect(AccountInvitation.find_by_token(old_token)).to have_attributes(revoke_reason: "superseded", revoked_by_id: owner.id)
      expect(AccountInvitation.find_by_token(new_token)).to be_usable
      expect(AccountInvitation.unfinished.where(user: pending).count).to eq(1)
      expect(page.at_css("#account-invitation-replaced").text.squish).to eq(I18n.t("account_invitations.admin.previous_revoked"))
      expect(response.body).not_to include(old_token)
      card = page.at_css('[data-controller="clipboard"]')
      expect(card["data-clipboard-auto-value"]).to eq("true")
      expect(card.at_css('button[data-action="clipboard#copy"]')).to be_present
      expect(page.css("a").map { |a| a["href"] }).to include(a_string_starting_with("https://wa.me/201012345678?text="))
      expect(page.at_css("#account-invitation-message").text).to include(new_token)

      get admin_user_path(pending)
      expect(response.body).not_to include(old_token, new_token)
    end

    it "activated employee (no password): no invitation box and no new link" do
      sign_in owner
      post admin_user_account_invitation_path(pending)
      AccountInvitation.update_all(contact_verified_at: Time.current, verification_method: "email_code", used_at: Time.current)
      pending.update_columns(activated_at: Time.current)

      get admin_user_path(pending)
      expect(response.body).not_to include('id="account-invitation"', I18n.t("account_invitations.admin.issue"),
                                           I18n.t("account_invitations.admin.reissue"))
      expect { post admin_user_account_invitation_path(pending) }.not_to change(AccountInvitation, :count)
      expect(response).not_to have_http_status(:ok)
    end

    it "a viewer without manage_employees sees no actions and can neither replace nor revoke an existing invitation" do
      OrganizationAccess::Identity::AccountInvitations.new.issue!(actor: owner, user_id: pending.id)
      viewer_role = create(:permission_role, business: business, permissions: %w[view_employees],
                                             permission_scopes: { "view_employees" => "all_branches" })
      viewer = create(:user, business: business, permission_role: viewer_role)
      sign_in viewer

      get admin_user_path(pending)
      expect(response.body).not_to include('id="account-invitation"', I18n.t("account_invitations.admin.reissue"))
      expect { post admin_user_account_invitation_path(pending) }.not_to change(AccountInvitation, :count)
      delete admin_user_account_invitation_path(pending)
      expect(AccountInvitation.unfinished.where(user: pending).count).to eq(1)
    end
  end

  it "requires sign-in" do
    post admin_user_account_invitation_path(pending)
    expect(response).to redirect_to(new_user_session_path)
    expect(AccountInvitation.count).to eq(0)
  end
end
