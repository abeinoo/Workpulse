require "rails_helper"

RSpec.describe OrganizationAccess::ApiTokenRetentionJob do
  let(:user) { create(:user, password: "secret-pass-1", password_confirmation: "secret-pass-1") }

  def issue = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: { install_id: SecureRandom.uuid }, ip: "10.1.2.3")

  it "erases IPs 90 days after a session ended and deletes it after a year (T-6)" do
    session = issue.session
    session.update_columns(revoked_at: 91.days.ago, revoked_reason: "logout")
    described_class.perform_now
    expect(session.reload.last_used_ip).to be_nil

    session.update_columns(revoked_at: 13.months.ago)
    described_class.perform_now
    expect(ApiSession.where(id: session.id)).to be_empty
  end

  it "keeps live sessions and their IP, and deletes expired access tokens" do
    pair = issue
    travel 2.days do
      described_class.perform_now
    end
    expect(pair.session.reload.last_used_ip.to_s).to eq("10.1.2.3")
    expect(ApiAccessToken.where(api_session_id: pair.session.id)).to be_empty
  end
end
