require "rails_helper"

# /users/sign_up no longer claims accounts (owner decision 2026-12-27): an
# existing, pending account was claimable by its mobile number alone. Both
# routes now explain the invitation; POST /users reads nothing, looks nothing
# up and changes nothing. Joining a business (/join, the 3asb directory) is
# untouched.
RSpec.describe "Retired sign-up account claim", type: :request do
  let(:business) { create(:business) }
  let!(:pending) { create(:user, :phone_only, :unregistered, business: business, phone_number: "01012345678") }

  def submit_claim(phone: "01012345678", password: "claim12345")
    post user_registration_path,
         params: { user: { phone_number: phone, password: password, password_confirmation: password } }
  end

  it "explains the invitation on the sign-up page, with no form" do
    get new_user_registration_path
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css("#account-activation-by-invitation")).to be_present
    expect(page.css("form input[type=password]")).to be_empty
    expect(response.body).to include(ERB::Util.html_escape(I18n.t("auth.register.invitation")))
  end

  it "never claims the pending account by its mobile number" do
    expect(User).not_to receive(:find_by_phone_login)
    submit_claim
    expect(response).to have_http_status(:gone)
    expect(pending.reload.encrypted_password).to be_blank
    expect(pending).to be_pending_activation
    expect(AuditLog.where(action: "account_registered")).to be_empty

    get root_path
    expect(response).to redirect_to(new_user_session_path)
  end

  it "answers an unknown number exactly like a pending one" do
    submit_claim
    known = [ response.status, response.body.gsub(/name="csrf-token" content="[^"]*"/, "") ]
    submit_claim(phone: "01099999999")
    expect([ response.status, response.body.gsub(/name="csrf-token" content="[^"]*"/, "") ]).to eq(known)
  end

  it "leaves the business registration link (join) in place" do
    expect(Rails.application.routes.recognize_path("/join", method: :get)).to include(controller: "users/registration_requests")
  end
end
