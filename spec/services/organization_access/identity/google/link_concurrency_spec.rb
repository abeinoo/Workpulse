require "rails_helper"

# Two users link the SAME Google account at the same moment, each on its own
# database connection (real commits). Each Link locks a different user row, so
# only the partial unique index can decide: exactly one link survives and the
# other caller gets :already_linked (docs/architecture/google_sign_in.md §8).
#
# Not transactional: refuses to start unless the test database is empty and
# truncates every table afterwards (harness of document_voider_concurrency_spec.rb).
RSpec.describe "Google link concurrency (two connections)" do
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

  it "lets exactly one of two simultaneous links of one Google account succeed" do
    business = create(:business)
    users = Array.new(2) { create(:user, business: business, password: "secret-pass-1", password_confirmation: "secret-pass-1") }
    requests = users.map do |user|
      nonce = OrganizationAccess::Identity::Google::Nonces.issue!(purpose: "link", user: user).nonce
      [ user, nonce, google_id_token(nonce: nonce, sub: "shared-google-sub") ]
    end

    start = Queue.new
    @threads = requests.map do |user, nonce, token|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true) do
          start.pop
          OrganizationAccess::Identity::Google::Link.new.call(actor_id: user.id, id_token: token, nonce: nonce,
                                                             password: "secret-pass-1")
        end
      end.tap { |thread| thread.report_on_exception = false }
    end
    2.times { start << true }
    results = @threads.map { |thread| thread.join(10)&.value || raise("link did not finish") }

    expect(results.count(&:ok?)).to eq(1)
    expect(results.reject(&:ok?).map(&:error)).to eq([ :already_linked ])
    expect(ExternalIdentity.live.where(subject: "shared-google-sub").count).to eq(1)
    expect(AuditLog.where(action: "external_identity_linked").count).to eq(1)
  end
end
