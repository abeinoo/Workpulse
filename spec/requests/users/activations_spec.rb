require "rails_helper"

# The one-time-code activation pages were retired on 2026-12-27: every
# action (old bookmarks included) lands on sign-in with the explanation and
# changes nothing.
RSpec.describe "Retired activation pages", type: :request do
  let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :account_activation) }
  let!(:pending) { create(:user, :unregistered, business: business, phone_number: "01012345678") }

  it "redirects every page to sign-in with the invitation explanation" do
    [ [ :get, "/users/activation/new" ], [ :post, "/users/activation" ], [ :get, "/users/activation/verify" ],
      [ :post, "/users/activation/confirm" ], [ :post, "/users/activation/resend" ], [ :get, "/users/activation/password" ],
      [ :patch, "/users/activation/complete" ] ].each do |verb, path|
      public_send(verb, path, params: { identifier: "01012345678", password: "secret-pass-1" })
      expect(response).to redirect_to(new_user_session_path)
      expect(flash[:notice]).to eq(I18n.t("account_invitations.retired_activation"))
    end
    expect(Messaging::Adapters::Fake.inbox).to be_empty
    expect(pending.reload).to be_pending_activation
  end
end
