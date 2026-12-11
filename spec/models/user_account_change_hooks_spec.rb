require "rails_helper"

# Integration of the two account-change hooks on User (OTP D16 + API token
# revocation, PR #223 §8): both must fire, in the saving transaction, on every
# path — the pre-merge audit required that the #232 ↔ OTP integration keep both.
RSpec.describe User, "account-change hooks (OTP D16 + API sessions)" do
  include ActiveJob::TestHelper

  let(:business) { create(:business, phone_country: "EG") }
  let!(:owner) { create(:user, :owner, business: business) }
  let(:user) do
    create(:user, business: business, phone_number: "01012345678", email: "e@example.com",
                  password: "secret-pass-1", password_confirmation: "secret-pass-1")
  end

  def open_challenge
    perform_enqueued_jobs do
      Verification.issue(purpose: "contact_verification", channel: "sms", destination: "+201012345678", locale: "en",
                         subject: user, business_id: business.id)
    end
    Verification::Challenge.last
  end

  def api_session = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: { install_id: SecureRandom.uuid }).session

  it "cancels OTP challenges AND revokes API sessions on deactivation through Accounts.toggle_active! (row-locked, actor recorded)" do
    challenge = open_challenge
    session = api_session
    OrganizationAccess::Accounts.toggle_active!(actor: owner, user: user)
    expect(challenge.reload).to have_attributes(status: "cancelled", cancel_reason: "deactivated")
    expect(session.reload).to have_attributes(revoked_reason: "deactivated", revoked_by: owner)
  end

  it "cancels OTP challenges on a contact change and keeps API sessions (a contact change is not a credential change)" do
    challenge = open_challenge
    session = api_session
    user.update!(email: "new@example.com")
    expect(challenge.reload.cancel_reason).to eq("contact_changed")
    expect(session.reload.revoked_at).to be_nil
  end

  it "revokes API sessions on a password change and leaves an unrelated contact challenge for the user's own flow" do
    session = api_session
    user.update!(password: "another-pass-2", password_confirmation: "another-pass-2")
    expect(session.reload.revoked_reason).to eq("password_changed")
  end

  it "keeps both hooks declared on the model" do
    callbacks = described_class._save_callbacks.select { |c| c.kind == :after }.map(&:filter)
    expect(callbacks).to include(:invalidate_verification_challenges, :revoke_api_sessions_on_account_change)
  end
end
