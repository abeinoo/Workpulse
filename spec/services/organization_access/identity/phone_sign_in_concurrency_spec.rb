require "rails_helper"

# Phone sign-in under real concurrency: several connections, real commits
# (docs/architecture/phone_otp_sign_in.md §8.6.3, T38, T39, T53, T75, T94).
RSpec.describe "Phone sign-in concurrency" do
  include_context "otp two connections"
  include ActiveJob::TestHelper

  let(:number) { "+201012345678" }

  before do
    create_phone_switch!(enabled: true)
    @business = create(:business, phone_country: "EG")
    @user = phone_user!(number, status: "verified", business: @business)
  end

  def flow = OrganizationAccess::Identity::PhoneSignIn.new

  def issued_code
    handle = nil
    perform_enqueued_jobs { handle = flow.start(phone: number, locale: "en").record }
    [ handle.public_id, otp_code_sent_to(number) ]
  end

  def issue_cookie = ->(user, generations) { OrganizationAccess::ApiTokens::CookieIssuer.new.call(user: user, generations: generations) }

  # Until some other backend waits for a lock. Inside a transaction PostgreSQL
  # keeps the first pg_stat_activity it read, so that snapshot is dropped each time.
  def wait_until_blocked
    50.times do
      waiting = ActiveRecord::Base.uncached do
        ActiveRecord::Base.connection.execute("SELECT pg_stat_clear_snapshot()")
        ActiveRecord::Base.connection.select_value("SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock'")
      end
      return true if waiting.to_i.positive?

      sleep 0.05
    end
    false
  end

  changes = {
    "a global disable"        => [ "feature_disabled", -> { set_phone_switch!(false) } ],
    "a business deactivation" => [ "business_deactivated", -> { phone_sql("UPDATE businesses SET active = false WHERE id = ?", @business.id) } ],
    "an override switched off" => [ "feature_disabled", -> { phone_sql(%q(UPDATE businesses SET settings = '{"otp_flows":{"phone_sign_in":false}}' WHERE id = ?), @business.id) } ],
    "a phone change"          => [ "contact_changed", -> { phone_sql("UPDATE users SET phone_number = '+201000000001' WHERE id = ?", @user.id) } ]
  }

  changes.each do |name, (reason, change)|
    it "#{name} during a sign-in waits for it, then ends its session (T38, T53)" do
      public_id, code = issued_code
      other = nil
      blocked = nil
      result = flow.verify(public_id: public_id, otp_code: code) do |user, generations|
        issued = issue_cookie.call(user, generations)
        other = on_other_connection { instance_exec(&change) }
        blocked = wait_until_blocked
        issued
      end
      value_of(other)

      expect(blocked).to be(true)
      expect(result).to be_ok
      expect(result.record.issued.session.reload.revoked_reason).to eq(reason)
      expect(OrganizationAccess::ApiTokens::CookieAuthenticator.call(credential: result.record.issued.credential)).to be_nil
    end

    it "#{name} committed first leaves nothing to sign in with (T39)" do
      public_id, code = issued_code
      value_of(on_other_connection { instance_exec(&change) })
      expect(flow.verify(public_id: public_id, otp_code: code, &issue_cookie).error).to eq(:invalid)
      expect(ApiSession.count).to eq(0)
    end

    it "control: without the locks #{name} commits first and the session survives as a row, but is refused" do
      public_id, code = issued_code
      allow_any_instance_of(OrganizationAccess::Identity::PhoneSignIn).to receive(:locked_account) do |_, proof|
        OrganizationAccess::Identity::PhoneSignInAccounts.find(proof.subject_id).tap { |found| found.user.association(:business).target = Business.find(found.business.id) }
      end
      result = flow.verify(public_id: public_id, otp_code: code) do |user, generations|
        value_of(on_other_connection { instance_exec(&change) })
        issue_cookie.call(user, generations)
      end
      expect(result.record.issued.session.reload.revoked_at).to be_nil # what the locks prevent
      expect(OrganizationAccess::ApiTokens::CookieAuthenticator.call(credential: result.record.issued.credential)).to be_nil
    end
  end

  it "signs in with one code exactly once" do
    public_id, code = issued_code
    attempt = -> { flow.verify(public_id: public_id, otp_code: code, &issue_cookie) }
    results = race(attempt, attempt, attempt, attempt)
    expect(results.count(&:ok?)).to eq(1)
    expect(results.reject(&:ok?).map(&:error)).to all(eq(:invalid))
    expect(ApiSession.count).to eq(1)
  end

  # §2.12: the promotion of an unverified number happens once, with the one session.
  it "signs an unverified number in exactly once, promotes it once and binds the session to the promoted generation" do
    @user.update_columns(phone_number_status: "unverified") # itself a phone_trust_lost event
    before = user_generation_events(@user).size
    public_id, code = issued_code
    attempt = -> { flow.verify(public_id: public_id, otp_code: code, &issue_cookie) }
    results = race(attempt, attempt, attempt, attempt)
    expect(results.count(&:ok?)).to eq(1)
    expect(results.reject(&:ok?).map(&:error)).to all(eq(:invalid))
    expect(ApiSession.count).to eq(1)
    expect(User.find(@user.id).phone_number_status).to eq("verified")
    expect(user_generation_events(@user).drop(before).map(&:first)).to eq([ "phone_trust_gained" ])
    session = results.find(&:ok?).record.issued
    expect(session.session.reload).to have_attributes(user_generation: phone_generation(@user), revoked_at: nil)
    expect(OrganizationAccess::ApiTokens::CookieAuthenticator.call(credential: session.credential)&.user&.id).to eq(@user.id)
  end

  it "answers the outcome of a number nobody holds exactly once for one code" do
    unknown = "+201099990078"
    handle = nil
    perform_enqueued_jobs { handle = flow.start(phone: unknown, locale: "en").record }
    code = otp_code_sent_to(unknown)
    attempt = -> { flow.verify(public_id: handle.public_id, otp_code: code, &issue_cookie) }
    errors = race(attempt, attempt, attempt).map(&:error)
    expect(errors.sort).to eq(%i[invalid invalid no_account])
    expect(ApiSession.count).to eq(0)
  end

  it "leaves one live challenge when codes are asked for at once" do
    start = -> { flow.start(phone: number, locale: "en") }
    expect(race(start, start, start)).to all(be_ok)
    expect(Verification::Challenge.where(status: "pending").count).to eq(1)
  end

  it "gives up instead of holding up a global disable behind a busy account (T94)" do
    public_id, code = issued_code
    stub_const("OrganizationAccess::Identity::PhoneSignIn::LOCK_TIMEOUT", "700ms")
    held = Queue.new
    release = Queue.new
    holder = on_other_connection { User.transaction { User.lock.find(@user.id) && held << true && release.pop } }
    held.pop
    signing_in = on_other_connection { flow.verify(public_id: public_id, otp_code: code, &issue_cookie) }
    expect(wait_until_blocked).to be(true)
    disable = on_other_connection { set_phone_switch!(false) }

    expect(value_of(signing_in).error).to eq(:invalid)
    value_of(disable)
    expect(ApiSession.count).to eq(0)
    release << true
    value_of(holder)
  end

  it "does not deadlock a refresh with a global disable (T75)" do
    public_id, code = issued_code
    pair = flow.verify(public_id: public_id, otp_code: code) do |user, generations|
      OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: { platform: "ios" }, generations: generations)
    end.record.issued

    disable = nil
    blocked = nil
    allow(OrganizationAccess::ApiTokens::PhoneSession).to receive(:usable?).and_wrap_original do |original, *args|
      disable ||= on_other_connection { set_phone_switch!(false) } # its trigger waits for the session row held here
      blocked = wait_until_blocked
      original.call(*args)
    end
    OrganizationAccess::ApiTokens::Refresher.new.call(refresh_token: pair.refresh_token)
    value_of(disable)

    expect(blocked).to be(true)
    expect(pair.session.reload.revoked_reason).to eq("feature_disabled")
  end

  it "takes no row lock when a request is authenticated (SR-4)" do
    public_id, code = issued_code
    issued = flow.verify(public_id: public_id, otp_code: code, &issue_cookie).record.issued
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, p| statements << p[:sql] }
    expect(OrganizationAccess::ApiTokens::CookieAuthenticator.call(credential: issued.credential)).to be_present
    expect(statements.grep(/FOR (UPDATE|SHARE)/)).to be_empty
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end
end
