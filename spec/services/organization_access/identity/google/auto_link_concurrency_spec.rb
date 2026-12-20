require "rails_helper"

# Concurrent FIRST Google sign-ins with automatic linking, each on its own
# database connection (real commits; docs/architecture/authentication_modernization.md §6):
# the same Google account twice → one link, both signed in to the same account;
# two Google accounts for one Work Pulse account → exactly one link, the other
# :identity_conflict.
#
# Not transactional: refuses to start unless the test database is empty and
# truncates every table afterwards (harness of document_voider_concurrency_spec.rb).
RSpec.describe "Google automatic-link concurrency (two connections)" do
  include GoogleSignInHelpers

  self.use_transactional_tests = false

  def self.data_tables(conn) = conn.tables - %w[schema_migrations ar_internal_metadata]

  around do |example|
    original = OrganizationAccess::Identity::Google::KeySet.shared
    OrganizationAccess::Identity::Google::KeySet.shared =
      OrganizationAccess::Identity::Google::KeySet.new(fetcher: -> { [ GoogleSignInHelpers.jwks_body, "max-age=3600" ] })
    example.run
  ensure
    OrganizationAccess::Identity::Google::KeySet.shared = original
  end

  before do
    @guard_passed = false
    conn = ActiveRecord::Base.connection
    dirty = self.class.data_tables(conn).select do |table|
      conn.select_value("SELECT EXISTS (SELECT 1 FROM #{conn.quote_table_name(table)})")
    end
    raise "test database not empty (#{dirty.first(5).join(', ')}…): refusing to run a truncating spec" if dirty.any?

    @guard_passed = true
  end

  after do
    threads = @threads || []
    threads.each { |thread| thread.join(10) || thread.kill }
    check = ConcurrencyConnectionCheck.call
    if @guard_passed && check.blocking.empty?
      conn = ActiveRecord::Base.connection
      conn.truncate_tables(*self.class.data_tables(conn))
    end
    problems = check.blocking + check.leaks
    raise "concurrency cleanup: #{problems.join('; ')}" if problems.any?
  end

  def run_concurrently(subs)
    business = create(:business)
    user = create(:user, business: business, email: "staff.person@gmail.com")
    user.update_column(:email_status, "legacy")
    requests = subs.map do |sub|
      nonce = OrganizationAccess::Identity::Google::Nonces.issue!(purpose: "sign_in").nonce
      [ nonce, google_id_token(nonce: nonce, sub: sub, email: "staff.person@gmail.com") ]
    end

    start = Queue.new
    @threads = requests.map do |nonce, token|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true) do
          start.pop
          OrganizationAccess::Identity::Google::SignIn.new.call(id_token: token, nonce: nonce)
        end
      end.tap { |thread| thread.report_on_exception = false }
    end
    subs.size.times { start << true }
    [ user, @threads.map { |thread| thread.join(10)&.value || raise("sign-in did not finish") } ]
  end

  it "links the same Google account once when it signs in twice at the same moment" do
    user, results = run_concurrently(%w[same-sub same-sub])

    expect(results).to all(be_ok)
    expect(results.map(&:record).uniq).to eq([ user ])
    expect(ExternalIdentity.live.where(subject: "same-sub").count).to eq(1)
    expect(AuditLog.where(action: "external_identity_linked").count).to eq(1)
  end

  it "links exactly one of two different Google accounts racing for one account" do
    user, results = run_concurrently(%w[sub-a sub-b])

    expect(results.count(&:ok?)).to eq(1)
    expect(results.reject(&:ok?).map(&:error)).to eq([ :identity_conflict ])
    expect(ExternalIdentity.live.where(user_id: user.id).count).to eq(1)
    expect(AuditLog.where(action: "external_identity_linked").count).to eq(1)
  end
end
