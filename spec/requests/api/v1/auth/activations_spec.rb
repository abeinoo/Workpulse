require "rails_helper"

# The one-time-code activation API was retired on 2026-12-27 (accounts are
# activated through account invitations): every endpoint answers 404 and
# nothing is sent, verified or written.
RSpec.describe "Retired activation API", type: :request do
  let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :account_activation) }
  let!(:pending) { create(:user, :unregistered, business: business, phone_number: "01012345678", email: "p@example.com") }

  %w[/api/v1/auth/activation /api/v1/auth/activation/resend /api/v1/auth/activation/status
     /api/v1/auth/activation/verify /api/v1/auth/activation/complete].each do |path|
    it "answers 404 at #{path}, even with the flow switched on" do
      post path, params: { identifier: "01012345678", challenge_token: "x", otp_code: "123456", activation_token: "x",
                           password: "secret-pass-1", password_confirmation: "secret-pass-1" }, as: :json
      expect(response).to have_http_status(:not_found)
      expect(Messaging::Adapters::Fake.inbox).to be_empty
      expect(Verification::Challenge.count).to eq(0)
      expect(pending.reload.encrypted_password).to be_blank
      expect(pending).to be_pending_activation
    end
  end
end
