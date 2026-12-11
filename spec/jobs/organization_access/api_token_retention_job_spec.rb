require "rails_helper"

RSpec.describe OrganizationAccess::ApiTokenRetentionJob do
  let(:user) { create(:user, password: "secret-pass-1", password_confirmation: "secret-pass-1") }

  def issue = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: { install_id: SecureRandom.uuid }, ip: "10.1.2.3")

  it "erases an IP 90 days after it was collected, even on a live session (T-6)" do
    stale = issue.session
    stale.update_columns(last_used_at: 91.days.ago)
    fresh = issue.session
    fresh.update_columns(last_used_at: 89.days.ago)
    2.times { described_class.perform_now } # idempotent
    expect(stale.reload.last_used_ip).to be_nil
    expect(stale.revoked_at).to be_nil
    expect(fresh.reload.last_used_ip.to_s).to eq("10.1.2.3")
  end

  it "keeps an ended session record for a year (its IP erased by collection age), then deletes it" do
    session = issue.session
    session.update_columns(revoked_at: 11.months.ago, revoked_reason: "logout", last_used_at: 11.months.ago)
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
