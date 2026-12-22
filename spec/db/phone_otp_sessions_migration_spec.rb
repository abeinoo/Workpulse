require "rails_helper"
require Rails.root.join("db/migrate/20261221100000_add_phone_sign_in_sessions_and_generations")

# M-P1's real `up` / `down` inside the example's transaction (PostgreSQL DDL is
# transactional; the index is built plainly there instead of CONCURRENTLY).
RSpec.describe "AddPhoneSignInSessionsAndGenerations migration (up / down / retry)" do
  let(:conn)      { ActiveRecord::Base.connection }
  let(:klass)     { AddPhoneSignInSessionsAndGenerations }
  let(:migration) { klass.new.tap { |m| m.verbose = false } }
  let(:models)    { [ User, Business, ApiSession, Verification::Challenge ] }

  after { models.each(&:reset_column_information) }

  def run(direction)
    migration.migrate(direction)
    models.each(&:reset_column_information)
  end

  # A schema load prints the same CHECK with its casts in other places.
  def without_casts(definition) = definition.gsub(/::(character varying|text)(\[\])?|[()]/, "")

  # Everything M-P1 owns, as PostgreSQL describes it.
  def catalog
    tables = klass::TABLES.keys + %w[users businesses api_sessions verification_challenges]
    list = tables.map { |t| conn.quote(t) }.join(", ")
    { constraints: conn.select_rows("SELECT conname, pg_get_constraintdef(oid), convalidated FROM pg_constraint WHERE conrelid::regclass::text IN (#{list}) ORDER BY 1").map { |name, definition, valid| [ name, without_casts(definition), valid ] },
      triggers: conn.select_rows("SELECT tgname, pg_get_triggerdef(oid) FROM pg_trigger WHERE NOT tgisinternal AND tgrelid::regclass::text IN (#{list}) ORDER BY 1"),
      functions: conn.select_rows("SELECT proname, prosrc FROM pg_proc WHERE proname IN (#{klass::FUNCTIONS.keys.map { |f| conn.quote(f) }.join(', ')}) ORDER BY 1"),
      columns: conn.select_rows("SELECT table_name, column_name, data_type, is_nullable, column_default FROM information_schema.columns WHERE table_schema = 'public' AND table_name IN (#{list}) ORDER BY 1, 2"),
      indexes: conn.select_rows("SELECT indexname, indexdef FROM pg_indexes WHERE schemaname = 'public' AND tablename IN (#{list}) ORDER BY 1") }
  end

  def reason_check = conn.select_value("SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'api_sessions_revoked_reason_check'")

  def challenge_check = conn.select_value("SELECT pg_get_constraintdef(oid) FROM pg_constraint WHERE conname = 'verification_challenges_phone_sign_in_generations'")

  # db/schema.rb is M-P1 followed by M-P2 (20261222100000), which replaces one
  # M-P1 CHECK; M-P1 itself is unchanged.
  it "restores the previous schema on down and builds exactly db/schema.rb again on up (with M-P2 after it)" do
    loaded = catalog
    run(:down)
    expect(klass::TABLES.keys.select { |t| conn.table_exists?(t) }).to be_empty
    expect(klass::COLUMNS.select { |table, column, _| conn.column_exists?(table, column) }).to be_empty
    expect(catalog.values_at(:triggers, :functions)).to eq([ [], [] ])
    expect(reason_check).to include("replaced_by_login").and not_include("feature_disabled")

    run(:up)
    # M-P1's own CHECK (three generations for every real phone sign-in challenge).
    expect(without_casts(challenge_check)).to start_with("CHECK num_nonnullsfeature_generation, business_generation, user_generation =")
    expect(challenge_check).not_to include("subject_id IS NULL")

    require Rails.root.join("db/migrate/20261222100000_allow_unbound_phone_sign_in_challenges")
    AllowUnboundPhoneSignInChallenges.new.tap { |m| m.verbose = false }.migrate(:up)
    expect(catalog).to eq(loaded)
    expect(catalog[:constraints].map(&:last)).to all(be(true))
  end

  it "keeps existing rows valid and unchanged, writes no event for them, and leaves the switch off" do
    # Created first (this release's code needs the new columns); down removes them.
    user = create(:user, phone_number: "+201001234567")
    pair = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: { platform: "ios" }, ip: "127.0.0.1")
    challenge = Verification.issue(purpose: "sign_in", channel: "email", destination: "a@example.com", locale: "en").record
    run(:down)
    before = ApiSession.last.attributes.merge(User.find(user.id).attributes)

    run(:up)
    session = ApiSession.last
    expect(session.attributes.merge(User.find(user.id).attributes)).to include(before)
    expect(session.attributes).to include("transport" => "bearer", "sign_in_method" => nil, "feature_generation" => nil)
    expect(phone_generation(user)).to eq(1)
    expect(phone_generation(user.business)).to eq(1)
    expect(OrganizationAccess::ApiTokens::Authenticator.call(token: pair.access_token, ip: "127.0.0.1")&.user).to eq(user)
    expect(Verification.handle(public_id: challenge.public_id, purpose: "sign_in")).to be_present
    expect(phone_switch).to include("enabled" => false, "generation" => 1)
    expect(switch_events.map { |e| e.values_at("change", "operator") }).to eq([ [ "initialized", "migration M-P1" ] ])
    expect(user_generation_events(user) + business_generation_events(user.business)).to be_empty
  end

  it "can be re-run without changing anything" do
    run(:down)
    run(:up)
    before = catalog
    run(:up)
    expect(catalog).to eq(before)
    expect(switch_events.size).to eq(1)
  end

  describe "down once something depends on it" do
    before do
      run(:down)
      run(:up)
    end

    let(:user) { create(:user, phone_number: "+201001234567", phone_number_status: "legacy") }

    def expect_forward_only
      expect { run(:down) }.to raise_error(StandardError, /forward-only now/)
      expect(conn.table_exists?("phone_sign_in_switch")).to be(true)
    end

    it("refuses after a user event") { phone_sql("UPDATE users SET phone_number = NULL WHERE id = ?", user.id) && expect_forward_only }
    it("refuses after a business event") { phone_sql("UPDATE businesses SET active = false WHERE id = ?", user.business_id) && expect_forward_only }
    it("refuses once the switch was used") { set_phone_switch!(true) && expect_forward_only }
    it("refuses with a phone session") { phone_api_session!(user) && expect_forward_only }
  end

  it "sets a lock timeout for the locking steps, and creates each table's triggers in one transaction (T84)" do
    run(:down)
    statements = []
    callback = ->(*, payload) { statements << payload[:sql] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { run(:up) }
    timeout = nil
    locking = statements.filter_map do |sql|
      timeout = sql[/lock_timeout = '(\w+)'/, 1] if sql.include?("SET lock_timeout")
      timeout = nil if sql.include?("RESET lock_timeout")
      [ sql[0, 60], timeout ] if sql.match?(/\A(CREATE TABLE|CREATE TRIGGER|ALTER TABLE .*(ADD|DROP) )/)
    end
    expect(locking.map(&:last)).to all(eq("5s"))
    expect(locking.count { |sql, _| sql.start_with?("CREATE TRIGGER") }).to eq(klass::TRIGGERS.values.sum(&:size))
  end
end
