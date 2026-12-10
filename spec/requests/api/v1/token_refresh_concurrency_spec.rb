require "rails_helper"

# Two simultaneous refreshes with the same refresh token (two connections): the
# row lock serializes them; the second sees the token used within the grace
# period and gets the SAME result (T-2) — never two different successors.
RSpec.describe "API token refresh concurrency (two connections)" do
  self.use_transactional_tests = false

  after do
    conn = ActiveRecord::Base.connection
    conn.truncate_tables(*(conn.tables - %w[schema_migrations ar_internal_metadata]))
  end

  it "never forks the rotation chain" do
    user = create(:user, password: "secret-pass-1", password_confirmation: "secret-pass-1")
    pair = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: { install_id: "x" })

    gate = Queue.new
    threads = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true) do
          gate.pop
          OrganizationAccess::ApiTokens::Refresher.new.call(refresh_token: pair.refresh_token)&.refresh_token
        end
      end
    end
    2.times { gate << true }
    results = threads.map { |t| t.join(10) && t.value }

    expect(results.compact.uniq.size).to eq(1)
    expect(ApiRefreshToken.where(api_session_id: pair.session.id).count).to eq(2)
    expect(ApiSession.find(pair.session.id).revoked_at).to be_nil
  end
end
