require "rails_helper"

# How a phone sign-in session lives and ends, on both transports
# (docs/architecture/phone_otp_sign_in.md §8.6–§8.8, §7.2).
RSpec.describe "Phone sign-in session lifecycle", type: :request do
  include ActiveJob::TestHelper

  let(:business) { create(:business, phone_country: "EG", default_locale: "en") }
  let(:owner)    { create(:user, :owner, business: business) }
  let(:user)     { phone_user!("+201012345678", status: "verified", business: business, password: "secret-pass-1", password_confirmation: "secret-pass-1") }

  before { create_phone_switch!(enabled: true) }

  def data = response.parsed_body["data"]
  def flags = OrganizationAccess::Identity::Flags

  # Both kinds of phone session of one user: the browser's cookie and a native app's token.
  def sign_in_everywhere!(person = user)
    phone_sign_in!(person)
    cookie = cookies[phone_cookie_name]
    travel 61.seconds
    verify_phone_tokens(*request_phone_code(person.phone_number))
    [ cookie, data.fetch("access_token") ]
  end

  def statuses(cookie, bearer)
    cookies[phone_cookie_name] = cookie
    get "/api/v1/me", as: :json
    browser = response.status
    cookies.delete(phone_cookie_name)
    get "/api/v1/me", headers: { "Authorization" => "Bearer #{bearer}" }, as: :json
    [ browser, response.status ]
  end

  def expect_ended(credentials, reason:)
    expect(statuses(*credentials)).to eq([ 401, 401 ])
    expect(ApiSession.where(sign_in_method: "phone_otp").pluck(:revoked_reason)).to all(eq(reason))
  end

  describe "expiry (T21)" do
    it "slides the idle expiry on use, once a minute, and never past the absolute expiry" do
      phone_sign_in!(user)
      session = ApiSession.last
      travel 29.days
      get "/api/v1/me", as: :json
      expect(session.reload.idle_expires_at).to be_within(5.seconds).of(30.days.from_now)

      travel 30.seconds
      expect { get("/api/v1/me", as: :json) }.not_to(change { session.reload.idle_expires_at })
      travel 29.days
      get "/api/v1/me", as: :json
      travel 29.days
      get "/api/v1/me", as: :json
      expect(session.reload.idle_expires_at).to eq(session.absolute_expires_at)
      travel_to session.absolute_expires_at + 1.second
      get "/api/v1/me", as: :json
      expect_phone_session_ended
    end

    it "ends an unused session after 30 days" do
      phone_sign_in!(user)
      travel 30.days + 1.second
      get "/api/v1/me", as: :json
      expect_phone_session_ended
    end

    it "does not count a refused request as use" do
      phone_sign_in!(user)
      travel 5.minutes
      expect do
        post "/api/v1/shifts", headers: phone_write_headers("wrong"), as: :json
        get "/api/v1/me", headers: { "Origin" => "https://evil.example" }, as: :json
      end.not_to(change { ApiSession.last.attributes })
    end
  end

  describe "existing revocations (T22, T25, T34)" do
    it "ends with a password change, a deactivation, an administrator and the user's own session list" do
      { "password_changed" => -> { user.update!(password: "another-pass-1", password_confirmation: "another-pass-1") },
        "deactivated"      => -> { user.update!(active: false) },
        "logout_all"       => -> { OrganizationAccess::ApiTokens::Revoker.revoke_all!(user_id: user.id, reason: :logout_all, actor: user) },
        "admin_revoked"    => -> { ApiSession.unrevoked.each { |s| OrganizationAccess::ApiTokens::Revoker.revoke!(session: s, reason: :admin_revoked, actor: owner) } }
      }.each do |reason, action|
        ApiSession.delete_all if ApiAccessToken.delete_all && ApiRefreshToken.delete_all
        user.update_columns(active: true)
        travel 1.hour
        credentials = sign_in_everywhere!(User.find(user.id))
        expect(statuses(*credentials)).to eq([ 200, 200 ])
        action.call
        expect_ended(credentials, reason: reason)
      end
    end

    it "ends once when one save changes the number and deactivates the person (T69)" do
      credentials = sign_in_everywhere!
      other = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: { install_id: "password-session" })
      expect { User.find(user.id).update!(phone_number: "+201000000001", active: false) }
        .to change { user_generation_events(user).size }.by(1)
      expect(ApiSession.where(sign_in_method: "phone_otp").pluck(:revoked_reason)).to eq([ "contact_changed" ] * 2)
      expect(other.session.reload.revoked_reason).to eq("deactivated")
      expect_ended(credentials, reason: "contact_changed")
    end

    it "counts towards the limit of ten sessions" do
      phone_sign_in!(user)
      first = ApiSession.last
      10.times { |i| travel(1.minute); OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: { install_id: "d#{i}" }) }
      expect(first.reload.revoked_reason).to eq("session_limit")
    end

    it "lists the session, and works without API tokens being on (T80)" do
      csrf = phone_sign_in!(user)
      get "/api/v1/auth/sessions", as: :json
      expect(data).to match([ a_hash_including("current" => true, "device_platform" => "web") ])
      allow(OrganizationAccess::ApiTokens).to receive(:enabled?).and_return(false)
      get "/api/v1/auth/sessions", as: :json
      expect(response).to have_http_status(:not_found)
      delete "/api/v1/auth/phone_otp/session", headers: phone_write_headers(csrf), as: :json
      expect(data).to eq("ended" => "phone_api_session")
    end

    it "refuses a session whose business is not the user's, and reports it (T29)" do
      phone_sign_in!(user)
      ApiSession.last.update_columns(business_id: create(:business).id)
      expect(Rails.error).to receive(:report).with(have_attributes(message: "api session business mismatch"), any_args)
      get "/api/v1/me", as: :json
      expect_phone_session_ended
    end
  end

  # What ends a phone session for good, whoever makes the change. Undoing the
  # change never brings it back.
  endings = {
    "the number changes" => [ "contact_changed", -> { user.update!(phone_number: "+201000000001") }, -> { user.update!(phone_number: "+201012345678") } ],
    "the number is replaced and put back by SQL" => [ "contact_changed",
      -> { phone_sql("UPDATE users SET phone_number = '+201000000001' WHERE id = ?", user.id) },
      -> { phone_sql("UPDATE users SET phone_number = '+201012345678' WHERE id = ?", user.id) } ],
    "the number loses its trust" => [ "contact_changed", -> { user.update_columns(phone_number_status: "unverified") },
                                      -> { user.update_columns(phone_number_status: "verified") } ],
    "the business's phone country changes" => [ "contact_changed", -> { business.update!(phone_country: "SA") }, -> { business.update!(phone_country: "EG") } ],
    "the business is deactivated" => [ "business_deactivated", -> { business.update_column(:active, false) }, -> { business.update_column(:active, true) } ],
    "the business switches phone sign-in off" => [ "feature_disabled",
      -> { flags.set!(business: business, flow: :phone_sign_in, value: false, actor: owner) },
      -> { flags.set!(business: business, flow: :phone_sign_in, value: true, actor: owner) } ],
    "phone sign-in is switched off globally" => [ "feature_disabled", -> { set_phone_switch!(false) }, -> { set_phone_switch!(true) } ]
  }
  endings.each do |name, (reason, change, undo)|
    it "ends when #{name}, and undoing it revives nothing (T23, T31, T37, T41, T42)" do
      other = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: { install_id: "password-session" })
      used = sign_in_everywhere!
      expect(statuses(*used)).to eq([ 200, 200 ])

      instance_exec(&change)
      expect(ApiSession.where(sign_in_method: "phone_otp").pluck(:revoked_reason)).to eq([ reason ] * 2) # recorded at once, unused
      expect_ended(used, reason: reason)
      instance_exec(&undo)
      expect_ended(used, reason: reason)
      expect(other.session.reload.revoked_at).to be_nil
    end
  end

  it "stays when the trust only becomes stronger (T60)" do
    user.update_columns(phone_number_status: "legacy")
    credentials = sign_in_everywhere!
    user.update_columns(phone_number_status: "verified")
    expect(statuses(*credentials)).to eq([ 200, 200 ])
  end

  describe "the at-use checks alone, with the triggers' revocation undone (T40, T44, T56)" do
    def unrevoke! = ApiSession.update_all(revoked_at: nil, revoked_reason: nil)

    it "refuse a stale generation and record why, once" do
      credentials = sign_in_everywhere!
      set_phone_switch!(false)
      set_phone_switch!(true)
      unrevoke!
      expect_ended(credentials, reason: "feature_disabled")
      statuses(*credentials)
      entries = AuditLog.where(action: "api_session_revoked").where("metadata::jsonb ->> 'detected' = 'at_use'")
      expect(entries.count).to eq(2)
      expect(entries.pluck(:actor_id)).to all(eq(user.id))
    end

    it "refuse when the switch row is missing, even with the business's override on" do
      enable_otp_flow(business, :phone_sign_in)
      credentials = sign_in_everywhere!
      phone_sql("ALTER TABLE phone_sign_in_switch DISABLE TRIGGER USER")
      phone_sql("DELETE FROM phone_sign_in_switch")
      phone_sql("ALTER TABLE phone_sign_in_switch ENABLE TRIGGER USER")
      expect(statuses(*credentials)).to eq([ 401, 401 ])
      request_phone_code(user.phone_number)
      expect(response).to have_http_status(:not_found)
    end

    it "refuse the refresh token of an ended session" do
      verify_phone_tokens(*request_phone_code(user.phone_number))
      refresh = data["refresh_token"]
      set_phone_switch!(false)
      unrevoke!
      post "/api/v1/auth/tokens/refresh", params: { refresh_token: refresh }, as: :json
      expect(response).to have_http_status(:unauthorized)
      expect(ApiSession.last.revoked_reason).to eq("feature_disabled")
    end

    it "refuse when the password changed behind the application's back" do
      credentials = sign_in_everywhere!
      user.update_columns(encrypted_password: User.new(password: "raw-change-1").encrypted_password)
      expect_ended(credentials, reason: "password_changed")
    end

    it "refuse the request even when the revocation cannot be audited; nothing is half-written (T31c)" do
      phone_sign_in!(user)
      set_phone_switch!(false)
      unrevoke!
      cookie = cookies[phone_cookie_name]
      allow(AuditLog).to receive(:create!).and_raise(ActiveRecord::StatementInvalid, "audit down")
      get "/api/v1/me", as: :json
      expect_phone_session_ended
      expect(ApiSession.last.revoked_at).to be_nil

      allow(AuditLog).to receive(:create!).and_call_original
      cookies[phone_cookie_name] = cookie
      get "/api/v1/me", as: :json
      expect(ApiSession.last.revoked_reason).to eq("feature_disabled")
    end
  end

  it "costs a phone request at most the switch row, and a request of another method nothing (T47)" do
    statements = lambda do |headers|
      list = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, p| list << p[:sql] unless p[:name] == "SCHEMA" || p[:cached] }
      get "/api/v1/auth/sessions", headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      list.map { |sql| sql.gsub(/\d+|\$\d+|'[^']*'/, "?") }
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end
    pair = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: { platform: "ios" })
    password = statements.call("Authorization" => "Bearer #{pair.access_token}")
    expect(password.grep(/phone_sign_in_switch/)).to be_empty

    verify_phone_tokens(*request_phone_code(user.phone_number))
    phone = statements.call("Authorization" => "Bearer #{data['access_token']}")
    expect(phone.sort - password.sort).to match([ /FROM "phone_sign_in_switch"/ ])
    expect(phone.size).to eq(password.size + 1)
  end

  describe "authorization (T26, T27, T28)" do
    let(:role) { create(:permission_role, business: business, permissions: %w[view_shifts manage_shifts]) }

    it "is the phone user's own, in their own business, and follows the current role" do
      user.update!(permission_role: role)
      theirs = create(:shift, business: create(:business))
      mine = create(:shift, business: business)
      csrf = phone_sign_in!(user)

      get "/api/v1/shifts", as: :json
      expect(data.map { |shift| shift["id"] }).to include(mine.id)
      expect(data.map { |shift| shift["id"] }).not_to include(theirs.id)
      get "/api/v1/employees", as: :json
      expect(response).to have_http_status(:forbidden)
      delete "/api/v1/shifts/#{theirs.id}", headers: phone_write_headers(csrf), as: :json
      expect(response).to have_http_status(:not_found)
      patch "/api/v1/shifts/#{mine.id}", params: { shift: { name: "Renamed" } }, headers: phone_write_headers(csrf), as: :json
      expect(response).to have_http_status(:ok)

      role.update!(permissions: [])
      patch "/api/v1/shifts/#{mine.id}", params: { shift: { name: "Again" } }, headers: phone_write_headers(csrf), as: :json
      expect(response).to have_http_status(:forbidden)
      expect(mine.reload.name).to eq("Renamed")
      get "/api/v1/me", as: :json
      expect(response).to have_http_status(:ok)
      expect(data.dig("access", "permissions")).to eq([])
    end
  end

  # §7.2 as amended by owner decision D4 (2026-12-24): the global switch is the
  # master. OFF: not offered at all (404, no code), whatever any override says.
  # ON: an override can only keep one business out.
  [ [ false, nil ], [ false, true ], [ false, false ] ].each do |(global, override)|
    it "with the switch off and the override #{override.inspect}: not offered, no code sent (T72, T83, D4)" do
      other = create(:business, phone_country: "EG")
      enable_otp_flow(other, :phone_sign_in) # an override ON elsewhere must not offer it either
      set_phone_switch!(global)
      flags.set!(business: business, flow: :phone_sign_in, value: override, actor: owner) unless override.nil?
      expect(flags.enabled?(:phone_sign_in, business: business.reload)).to be(false)
      expect(flags.enabled?(:phone_sign_in, business: other.reload)).to be(false)
      expect(flags.phone_sign_in_offered?).to be(false)

      _token, code = request_phone_code(user.phone_number) # runs any delivery job it would enqueue
      expect(response).to have_http_status(:not_found)
      expect(code).to be_nil
      expect(Messaging::Adapters::Fake.inbox).to be_empty
      expect(Verification::Challenge.count).to eq(0)
    end
  end

  { [ true, nil ] => true, [ true, true ] => true, [ true, false ] => false }.each do |(global, override), effective|
    it "with the switch on and the override #{override.inspect}: #{effective ? 'signs in' : 'does not'} (T72, T83, D4)" do
      set_phone_switch!(global)
      flags.set!(business: business, flow: :phone_sign_in, value: override, actor: owner) unless override.nil?
      expect(flags.enabled?(:phone_sign_in, business: business.reload)).to eq(effective)

      token, code = request_phone_code(user.phone_number)
      expect(response).to have_http_status(:accepted)
      expect(code).to be_present # §2.12: the number is proven first, whatever the flag
      verify_phone_session(token, code)
      if effective
        get "/api/v1/me", as: :json
        expect(response).to have_http_status(:ok)
      else
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body.dig("error", "details", 0, "code")).to eq("auth.account_unavailable")
        expect(ApiSession.count).to eq(0)
        get "/api/v1/me", as: :json
        expect(response).to have_http_status(:unauthorized)
      end
    end
  end

  it "ends the sessions of a business with its override on when the global switch goes off, and keeps it out until the switch is on again (T72, D4)" do
    enable_otp_flow(business, :phone_sign_in)
    credentials = sign_in_everywhere!
    set_phone_switch!(false)
    expect_ended(credentials, reason: "feature_disabled")
    travel 1.hour
    _token, code = request_phone_code(user.phone_number)
    expect(response).to have_http_status(:not_found)
    expect(code).to be_nil
    get "/api/v1/me", as: :json
    expect(response).to have_http_status(:unauthorized)

    set_phone_switch!(true)
    phone_sign_in!(user)
    get "/api/v1/me", as: :json
    expect(response).to have_http_status(:ok)
  end
end
