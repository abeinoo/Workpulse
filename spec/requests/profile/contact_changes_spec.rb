require "rails_helper"

RSpec.describe "Profile contact change (web)", type: :request do
  include ActiveJob::TestHelper

  let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :contact_change) }
  let(:user) do
    create(:user, business: business, phone_number: "01012345678", email: nil,
                  password: "secret-pass-1", password_confirmation: "secret-pass-1")
  end

  before { sign_in user }

  it "changes the phone number with password + code and notifies the old number" do
    get new_profile_contact_change_path(kind: "phone_number")
    expect(response).to have_http_status(:ok)
    perform_enqueued_jobs do
      post profile_contact_change_path, params: { kind: "phone_number", new_value: "01099999999",
                                                  current_password: "secret-pass-1", channel: "sms" }
    end
    expect(response).to redirect_to(verify_profile_contact_change_path)
    post confirm_profile_contact_change_path, params: { otp_code: otp_code_sent_to("+201099999999") }
    expect(response).to redirect_to(profile_contacts_path)
    expect(user.reload.phone_number).to eq("+201099999999")
    expect(Messaging::Adapters::Fake.last_to("+201012345678").template).to eq("contact_changed_notice")
  end

  it "answers a wrong password and a taken value with the same generic message (Q-F2)" do
    create(:user, business: create(:business), phone_number: "01077777777")
    post profile_contact_change_path, params: { kind: "phone_number", new_value: "01088888888", current_password: "nope", channel: "sms" }
    wrong_password = [ response.status, flash[:alert] ]
    post profile_contact_change_path, params: { kind: "phone_number", new_value: "01077777777", current_password: "secret-pass-1", channel: "sms" }
    expect([ response.status, flash[:alert] ]).to eq(wrong_password)
    expect(flash[:alert]).to eq(I18n.t("profile.contact_change.errors.change_refused"))
  end

  it "no longer lets the employee change their own phone through the profile form fields" do
    expect(UserPolicy.new(user, user).permitted_attributes).not_to include(:phone_number)
  end
end
