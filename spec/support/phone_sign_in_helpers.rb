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
