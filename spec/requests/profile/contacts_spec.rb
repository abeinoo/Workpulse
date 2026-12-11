require "rails_helper"

RSpec.describe "Profile contact verification (web)", type: :request do
  include ActiveJob::TestHelper

  let(:business) { create(:business, phone_country: "EG") }
  let(:user) { create(:user, business: business, phone_number: "01012345678", email: "a@example.com") }

  before { sign_in user }

  it "shows each contact's trust state" do
    user.update_columns(phone_number_status: "legacy")
    get profile_contacts_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(I18n.t("contact_trust.legacy"), I18n.t("contact_trust.unverified"))
    expect(response.body).to include(I18n.t("profile.contacts.verification_unavailable"))
  end

  it "verifies a phone number end to end when the flow is on" do
    enable_otp_flow(business, :contact_verification)
    get profile_contacts_path
    expect(response.body).to include(I18n.t("profile.contacts.verify_via", channel: "SMS"))

    perform_enqueued_jobs { post start_profile_contacts_path, params: { kind: "phone_number", channel: "sms" } }
    expect(response).to redirect_to(verify_profile_contacts_path)
    get verify_profile_contacts_path
    expect(response.body).to include(I18n.t("otp.form.code_label"))
    expect(response.body).not_to include(otp_code_sent_to("+201012345678"))

    post confirm_profile_contacts_path, params: { otp_code: otp_code_sent_to("+201012345678") }
    expect(response).to redirect_to(profile_contacts_path)
    expect(user.reload.phone_number_status).to eq("verified")
  end

  it "re-renders on a wrong code" do
    enable_otp_flow(business, :contact_verification)
    perform_enqueued_jobs { post start_profile_contacts_path, params: { kind: "phone_number", channel: "sms" } }
    code = otp_code_sent_to("+201012345678")
    post confirm_profile_contacts_path, params: { otp_code: code == "000000" ? "111111" : "000000" }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include(I18n.t("otp.errors.invalid"))
  end

  it "refuses to start while the flow is off" do
    post start_profile_contacts_path, params: { kind: "phone_number", channel: "sms" }
    expect(response).to redirect_to(profile_contacts_path)
    expect(flash[:alert]).to eq(I18n.t("otp.errors.unavailable"))
    expect(Verification::Challenge.count).to eq(0)
  end

  it "requires sign-in" do
    sign_out user
    get profile_contacts_path
    expect(response).to redirect_to(new_user_session_path)
  end
end
