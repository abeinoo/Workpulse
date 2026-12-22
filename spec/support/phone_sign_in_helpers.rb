# Phone sign-in database fixtures (M-P1). A database built from db/schema.rb has
# no switch row, which means "phone sign-in off"; specs create it explicitly.
module PhoneSignInHelpers
  def phone_sql(sql, *binds)
    ActiveRecord::Base.connection.execute(ActiveRecord::Base.sanitize_sql([ sql, *binds ]))
  end

  # A new user whose number already has `status` at generation 1 (the model
  # resets the status of a new number to "unverified").
  def phone_user!(number, status:, **attributes)
    user = build(:user, phone_number: number, phone_number_status: status, **attributes)
    allow(user).to receive(:reset_changed_contact_trust)
    user.save!
    User.find(user.id)
  end

  def phone_switch
    ActiveRecord::Base.connection.select_one("SELECT enabled, generation, changed_at FROM phone_sign_in_switch WHERE id = 1")
  end

  def create_phone_switch!(enabled: false)
    phone_sql("INSERT INTO phone_sign_in_switch (id, enabled) VALUES (1, false)")
    set_phone_switch!(true) if enabled
  end

  def set_phone_switch!(enabled) = phone_sql("UPDATE phone_sign_in_switch SET enabled = ? WHERE id = 1", enabled)

  def phone_generation(record)
    record.class.uncached { record.class.where(id: record.id).pick(Arel.sql("phone_session_generation")) }
  end

  # A stored phone API session, bound to the current (or the given) generations.
  def phone_api_session!(user, transport: "cookie", feature: nil, business: nil, user_generation: nil)
    now = Time.current
    id = ActiveRecord::Base.connection.select_value(ActiveRecord::Base.sanitize_sql([ <<~SQL, {
      INSERT INTO api_sessions (public_id, business_id, user_id, credential_fingerprint, absolute_expires_at, idle_expires_at,
                                created_at, updated_at, sign_in_method, transport,
                                feature_generation, business_generation, user_generation)
      VALUES (:public_id, :business_id, :user_id, 'x', :absolute, :idle, :now, :now, 'phone_otp', :transport,
              :feature, :business, :user_generation)
      RETURNING id
    SQL
      public_id: SecureRandom.uuid, business_id: user.business_id, user_id: user.id, transport: transport,
      absolute: now + 90.days, idle: now + 30.days, now: now,
      feature: feature || phone_switch.fetch("generation"),
      business: business || phone_generation(user.business), user_generation: user_generation || phone_generation(user)
    } ]))
    ApiSession.find(id)
  end

  def user_generation_events(user) = generation_events("user_phone_session_generation_events", "user_id", user.id)
  def business_generation_events(business) = generation_events("phone_session_generation_events", "business_id", business.id)

  # [ [cause, before, after, revoked_count], … ] oldest first.
  def generation_events(table, column, id)
    ActiveRecord::Base.connection.select_rows(<<~SQL.squish)
      SELECT cause, generation_before, generation_after, revoked_count FROM #{table} WHERE #{column} = #{Integer(id)} ORDER BY id
    SQL
  end

  def switch_events
    ActiveRecord::Base.connection.select_all("SELECT * FROM phone_sign_in_switch_events ORDER BY id").to_a
  end

  # The statement is refused by PostgreSQL; the example's transaction stays usable.
  def expect_refused(pattern, &block)
    expect { ActiveRecord::Base.transaction(requires_new: true, &block) }.to raise_error(ActiveRecord::StatementInvalid, pattern)
  end
end

RSpec.configure do |config|
  config.include PhoneSignInHelpers
end

# Phone sign-in through the API, as the browser application calls it.
module PhoneSignInRequestHelpers
  PHONE_ORIGIN = "http://app.test".freeze # config/phone_sign_in.yml, test

  def phone_browser_headers(**extra) = { "Origin" => PHONE_ORIGIN, "Sec-Fetch-Site" => "same-origin", "Sec-Fetch-Mode" => "cors" }.merge(extra)

  def phone_cookie_name = Api::PhoneCookieRealm.cookie_name

  def set_cookie_lines = Array(response.headers["Set-Cookie"]).flat_map { |value| value.split("\n") }

  # The two cookies that can sign somebody in to the HTML application.
  def html_cookie_lines = set_cookie_lines.grep(/\A(_work_pulse_session|remember_user_token)=/)

  def expect_no_html_cookies = expect(html_cookie_lines).to be_empty, html_cookie_lines.join("\n")

  # Requests a code and returns [challenge_token, code]; code nil when nothing was sent.
  def request_phone_code(number, headers: phone_browser_headers, **params)
    Messaging::Adapters::Fake.clear!
    perform_enqueued_jobs do
      post "/api/v1/auth/phone_otp", params: { phone: number, **params }, headers: headers, as: :json
    end
    [ response.parsed_body.dig("data", "challenge_token"), otp_code_sent_to(number) ]
  end

  def verify_phone_session(token, code, headers: phone_browser_headers)
    post "/api/v1/auth/phone_otp/session", params: { challenge_token: token, otp_code: code }, headers: headers, as: :json
  end

  def verify_phone_tokens(token, code, headers: {}, device: { platform: "ios", install_id: SecureRandom.uuid })
    post "/api/v1/auth/phone_otp/tokens", params: { challenge_token: token, otp_code: code, device: device },
                                          headers: headers, as: :json
  end

  # Signs in by phone in this example's browser; returns the CSRF token.
  def phone_sign_in!(user)
    verify_phone_session(*request_phone_code(user.phone_number))
    expect(response).to have_http_status(:ok), response.body
    response.parsed_body.dig("data", "csrf_token")
  end

  def phone_write_headers(csrf, **extra) = phone_browser_headers("X-CSRF-Token" => csrf, **extra)

  def expect_phone_session_ended
    expect(response).to have_http_status(:unauthorized)
    expect(response.parsed_body.dig("error", "details", 0, "code")).to eq("auth.api_session_ended")
    expect(set_cookie_lines.grep(/\A#{Regexp.escape(phone_cookie_name)}=;/).size).to eq(1)
    expect_no_html_cookies
  end
end

RSpec.configure do |config|
  config.include PhoneSignInRequestHelpers, type: :request
end
