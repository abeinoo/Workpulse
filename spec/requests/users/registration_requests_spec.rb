require "rails_helper"

RSpec.describe "OTP self-registration (web /join)", type: :request do
  include ActiveJob::TestHelper

  let(:business) { registration_business(name: "Gedo") }
  let!(:owner) { create(:user, :owner, business: business) }
  let!(:link) { registration_link_for(business, actor: owner) }

  it "exchanges the link token for the session and redirects to the clean URL with no referrer" do
    get join_path(registration_token: link.token)
    expect(response).to redirect_to(join_path)
    expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
    expect(response.location).not_to include(link.token)
    follow_redirect!
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Gedo")
    expect(response.body).not_to include(link.token)
  end

  it "submits a request end to end and always answers submitted" do
    get join_path(registration_token: link.token)
    perform_enqueued_jobs do
      post join_path, params: { first_name: "Mona", last_name: "Ali", identifier: "01012345678", channel: "sms" }
    end
    expect(response).to redirect_to(verify_join_path)
    post confirm_join_path, params: { otp_code: otp_code_sent_to("+201012345678") }
    expect(response).to redirect_to(join_submitted_path)
    expect(RegistrationRequest.last).to have_attributes(business: business, first_name: "Mona", status: "pending_review")
  end

  it "shows the generic invalid page for an unknown or revoked token (link replay after revocation)" do
    token = link.token
    OrganizationAccess::Identity::RegistrationLinks.new.revoke!(actor: owner)
    get join_path(registration_token: token)
    follow_redirect!
    expect(response).to have_http_status(:not_found)
    expect(response.body).to include(I18n.t("registration.invalid_link_title"))

    get join_path(registration_token: "made-up")
    follow_redirect!
    expect(response).to have_http_status(:not_found)
  end

  it "stops a session whose link was rotated mid-flow" do
    get join_path(registration_token: link.token)
    OrganizationAccess::Identity::RegistrationLinks.new.rotate!(actor: owner)
    post join_path, params: { first_name: "Mona", last_name: "Ali", identifier: "01012345678", channel: "sms" }
    expect(response).to have_http_status(:not_found)
    expect(Verification::Challenge.count).to eq(0)
  end

  it "never takes the business from the request" do
    other = registration_business
    get join_path(registration_token: link.token)
    perform_enqueued_jobs do
      post join_path, params: { first_name: "A", last_name: "B", identifier: "01012345678", channel: "sms", business_id: other.id }
    end
    post confirm_join_path, params: { otp_code: otp_code_sent_to("+201012345678") }
    expect(RegistrationRequest.last.business).to eq(business)
  end

  it "shows the unavailable page while the business flow is off" do
    off = create(:business)
    off_link = registration_link_for(off)
    get join_path(registration_token: off_link.token)
    follow_redirect!
    expect(response.body).to include(I18n.t("registration.unavailable_title"))
  end
end
