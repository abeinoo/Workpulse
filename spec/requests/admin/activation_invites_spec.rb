require "rails_helper"

RSpec.describe "Admin activation invite (OTP D5)", type: :request do
  let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :account_activation) }
  let(:owner) { create(:user, :owner, business: business) }
  let!(:pending) { create(:user, :unregistered, business: business, phone_number: "01012345678", email: nil) }

  it "shows the invite button for a pending employee and sends the invite" do
    sign_in owner
    get admin_user_path(pending)
    expect(response.body).to include(I18n.t("otp.invite.via", channel: "SMS", kind: I18n.t("profile.contacts.labels.phone_number")))

    post admin_user_activation_invite_path(pending), params: { kind: "phone_number", channel: "sms" }
    expect(response).to redirect_to(admin_user_path(pending))
    expect(flash[:notice]).to eq(I18n.t("otp.invite.sent"))
    expect(Messaging::Adapters::Fake.last_to("+201012345678")).to be_present
  end

  it "builds the link from the configured host, never the request Host header (audit L5)" do
    sign_in owner
    post admin_user_activation_invite_path(pending), params: { kind: "phone_number", channel: "sms" },
                                                     headers: { "Host" => "evil.example.net" }
    body = Messaging::Adapters::Fake.last_to("+201012345678").body
    expect(body).to include("http://example.com/users/activation/new")
    expect(body).not_to include("evil.example.net")
  end

  it "refuses an employee of another business" do
    sign_in owner
    foreign = create(:user, :unregistered, phone_number: "01099999999")
    post admin_user_activation_invite_path(foreign), params: { kind: "phone_number", channel: "sms" }
    expect(response).to have_http_status(:not_found).or redirect_to(root_path)
    expect(Messaging::Adapters::Fake.inbox).to be_empty
  end

  it "refuses a user without permission to edit employees" do
    viewer_role = create(:permission_role, business: business, permissions: %w[view_employees],
                                           permission_scopes: { "view_employees" => "all_branches" })
    viewer = create(:user, business: business, permission_role: viewer_role)
    sign_in viewer
    post admin_user_activation_invite_path(pending), params: { kind: "phone_number", channel: "sms" }
    expect(Messaging::Adapters::Fake.inbox).to be_empty
  end

  it "hides the button while the flow is off" do
    off = create(:business, phone_country: "EG")
    off_owner = create(:user, :owner, business: off)
    off_pending = create(:user, :unregistered, business: off, phone_number: "01077777777")
    sign_in off_owner
    get admin_user_path(off_pending)
    expect(response.body).not_to include(I18n.t("otp.invite.via", channel: "SMS", kind: I18n.t("profile.contacts.labels.phone_number")))
  end
end
