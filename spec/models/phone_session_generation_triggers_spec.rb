require "rails_helper"

# M-P1 database rules of phone sign-in (docs/architecture/phone_otp_sign_in.md
# §8.6.3, §8.6.4). Almost everything here is raw SQL: the rules must hold for
# every writer, not only for the models.
RSpec.describe "Phone session generation triggers" do
  let!(:business) { create(:business, phone_country: "EG") }
  let!(:user)     { phone_user!("+201001234567", status: "legacy", business: business) }

  def update_user(assignments, *binds) = phone_sql("UPDATE users SET #{assignments} WHERE id = #{user.id}", *binds)
  def update_business(assignments, *binds) = phone_sql("UPDATE businesses SET #{assignments} WHERE id = #{business.id}", *binds)
  def override(value) = { "otp_flows" => { "phone_sign_in" => value } }.to_json

  # Test-only triggers live inside the example's transaction and disappear with it.
  def failing_insert_trigger!(table)
    phone_sql("CREATE FUNCTION public.spec_fail() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'forced failure'; END; $$")
    phone_sql("CREATE TRIGGER aa_spec_fail BEFORE INSERT ON #{table} FOR EACH ROW EXECUTE FUNCTION public.spec_fail()")
  end

  describe "users (T54, T60–T62, T70, T71)" do
    { "changed" => [ "phone_number = '+201009999999'", "phone_number_changed" ],
      "removed" => [ "phone_number = NULL", "phone_number_removed" ],
      "blanked" => [ "phone_number = ''", "phone_number_removed" ],
      "trust lost" => [ "phone_number_status = 'unverified'", "phone_trust_lost" ],
      "changed and trust reset together" => [ "phone_number = '+201009999999', phone_number_status = 'unverified'", "phone_number_changed" ],
      "removed and trust cleared together" => [ "phone_number = NULL, phone_number_status = NULL", "phone_number_removed" ]
    }.each do |label, (assignments, cause)|
      it "advances once with one event when the number is #{label}" do
        create_phone_switch!
        session = phone_api_session!(user)
        update_user(assignments)
        expect(phone_generation(user)).to eq(2)
        expect(user_generation_events(user)).to eq([ [ cause, 1, 2, 1 ] ])
        expect(session.reload).to have_attributes(revoked_reason: "contact_changed", revoked_at: be_present)
      end
    end

    it "advances when trust is gained, to verified and to legacy" do
      update_user("phone_number_status = 'unverified'")
      update_user("phone_number_status = 'verified'")
      update_user("phone_number_status = 'unverified'")
      update_user("phone_number_status = 'legacy'")
      expect(user_generation_events(user).map(&:first)).to eq(%w[phone_trust_lost phone_trust_gained phone_trust_lost phone_trust_gained])
      expect(phone_generation(user)).to eq(5)
    end

    it "changes nothing for trusted → trusted, untrusted → untrusted and unrelated updates" do
      create_phone_switch!
      session = phone_api_session!(user)
      update_user("phone_number_status = 'verified'")
      update_user("phone_number_status = 'legacy'")
      update_user("first_name = 'Mona'")
      update_user("phone_number = phone_number")
      expect(phone_generation(user)).to eq(1)
      expect(user_generation_events(user)).to be_empty
      expect(session.reload.revoked_at).to be_nil

      other = phone_user!("+201001234568", status: "unverified", business: business)
      phone_sql("UPDATE users SET phone_number_status = NULL WHERE id = ?", other.id)
      phone_sql("UPDATE users SET phone_number_status = 'unverified' WHERE id = ?", other.id)
      expect(user_generation_events(other)).to be_empty
    end

    it "never returns to an old value: number A → B → A advances twice (T52, T62)" do
      update_user("phone_number = '+201009999999'")
      update_user("phone_number = '+201001234567'")
      update_user("phone_number = '+201001234567'")
      expect(phone_generation(user)).to eq(3)
      expect(user_generation_events(user).size).to eq(2)
    end

    it "advances once through the model, whose callback also resets the trust" do
      user.update!(phone_number: "+201007777777")
      expect(phone_generation(user)).to eq(2)
      expect(user_generation_events(user).map(&:first)).to eq([ "phone_number_changed" ])
    end

    it "advances each qualifying row of a multi-row update exactly once" do
      second = phone_user!("+201001234568", status: "verified", business: business)
      third  = phone_user!("+201001234569", status: "unverified", business: business)
      phone_sql("UPDATE users SET phone_number_status = 'unverified' WHERE id IN (?)", [ user.id, second.id, third.id ])
      expect([ user, second, third ].map { |u| phone_generation(u) }).to eq([ 2, 2, 1 ])

      phone_sql("UPDATE users SET phone_number = '+2010055555' || users.id FROM (VALUES (1), (2)) AS twice(n) WHERE users.id = ?", user.id)
      expect(phone_generation(user)).to eq(3)
      expect(user_generation_events(user).size).to eq(2)
    end

    it "leaves the sessions of other methods and other users alone" do
      create_phone_switch!
      bearer = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id, device: { platform: "ios" }, ip: "127.0.0.1")
      colleague_session = phone_api_session!(create(:user, business: business, phone_number: "+201001234568"))
      update_user("phone_number = '+201009999999'")
      expect(ApiSession.where(user_id: user.id, sign_in_method: nil).pluck(:revoked_at)).to eq([ nil ])
      expect(bearer).to be_present
      expect(colleague_session.reload.revoked_at).to be_nil
    end
  end

  describe "businesses (T31, T41, T42, T57, T65, T71, T82)" do
    it "advances and ends the phone sessions on deactivation; reactivation restores nothing" do
      create_phone_switch!
      session = phone_api_session!(user)
      update_business("active = false")
      update_business("active = true")
      expect(phone_generation(business)).to eq(2)
      expect(business_generation_events(business)).to eq([ [ "business_deactivated", 1, 2, 1 ] ])
      expect(session.reload.revoked_reason).to eq("business_deactivated")
    end

    it "advances on every override change that does not end in ON, and not on OFF/unset → ON" do
      update_business("settings = ?", override(true))
      expect(phone_generation(business)).to eq(1)
      update_business("settings = ?", override(false))   # true → false
      update_business("settings = ?", override(nil))     # false → absent
      update_business("settings = ?", override(false))   # absent → false
      expect(phone_generation(business)).to eq(4)
      update_business("settings = ?", override(true))    # false → true
      update_business("settings = ?", "{}")              # true → absent
      expect(phone_generation(business)).to eq(5)
      expect(business_generation_events(business).map(&:first).uniq).to eq([ "feature_disabled" ])
    end

    it "does not advance for other settings or columns" do
      update_business("settings = ?", { "otp_flows" => { "registration" => true }, "x" => 1 }.to_json)
      update_business("name = 'New name', timezone = 'Africa/Cairo'")
      expect(phone_generation(business)).to eq(1)
    end

    it "treats a document it cannot read as off, and advances on every change of it" do
      on_unreadable  = '{"note":"\u0000","otp_flows":{"phone_sign_in":true}}'
      off_unreadable = '{"note":"\u0000","otp_flows":{"phone_sign_in":false}}'
      update_business("settings = ?", override(true))
      [ on_unreadable, off_unreadable, on_unreadable, "not json", "still not json" ].each { |doc| update_business("settings = ?", doc) }
      expect(phone_generation(business)).to eq(6)
    end

    it "reads an override exactly as Ruby does" do
      readings = { nil => "absent", "" => "absent", "null" => "absent", "[]" => "absent", '{"otp_flows":[]}' => "absent",
                   override(nil) => "absent", override(true) => "true", override(false) => "false",
                   override("true") => "unreadable", override(1) => "unreadable", "{" => "unreadable" }
      readings.each do |document, expected|
        quoted = ActiveRecord::Base.connection.quote(document)
        expect(ActiveRecord::Base.connection.select_value("SELECT phone_sign_in_override(#{quoted})")).to eq(expected), document.inspect
      end
    end

    it "advances on a phone country change" do
      update_business("phone_country = 'SA'")
      expect(business_generation_events(business)).to eq([ [ "phone_country_changed", 1, 2, 0 ] ])
    end

    it "advances once for several causes at once, by precedence" do
      update_business("settings = ?", override(true))
      create_phone_switch!
      session = phone_api_session!(user)
      update_business("active = false, phone_country = 'SA', settings = ?", override(false))
      expect(business_generation_events(business)).to eq([ [ "business_deactivated", 1, 2, 1 ] ])
      expect(session.reload.revoked_reason).to eq("business_deactivated")
    end

    it "advances through FlagChange in the same transaction as its audit entry" do
      owner = create(:user, :owner, business: business)
      OrganizationAccess::Identity::Flags.set!(business: business, flow: :phone_sign_in, value: false, actor: owner)
      expect(business_generation_events(business.reload)).to eq([ [ "feature_disabled", 1, 2, 0 ] ])
      expect(AuditLog.where(action: "otp_flow_changed", auditable: business).count).to eq(1)
    end

    it "refuses to delete a business with events, keeping both (T103, D-4)" do
      other = create(:business)
      phone_sql("UPDATE businesses SET active = false WHERE id = ?", other.id)
      expect_refused(/fk_phone_session_generation_events_business/) { phone_sql("DELETE FROM businesses WHERE id = ?", other.id) }
      expect(business_generation_events(other).size).to eq(1)
    end
  end

  describe "the global switch (T31a, T37, T43, T45, T76, T96)" do
    it "starts disabled at generation 1 with one event, and refuses a supplied generation or an enabled start" do
      expect_refused(/maintained by the database/) { phone_sql("INSERT INTO phone_sign_in_switch (id, enabled, generation) VALUES (1, false, 7)") }
      expect_refused(/starts disabled/) { phone_sql("INSERT INTO phone_sign_in_switch (id, enabled) VALUES (1, true)") }
      create_phone_switch!
      expect(phone_switch).to include("enabled" => false, "generation" => 1)
      expect(switch_events.map { |e| e["change"] }).to eq([ "initialized" ])
      expect_refused(/phone_sign_in_switch_singleton/) { phone_sql("INSERT INTO phone_sign_in_switch (id, enabled) VALUES (2, false)") }
    end

    it "advances on disable only, ends every phone session, and never revives one" do
      create_phone_switch!(enabled: true)
      sessions = [ phone_api_session!(user), phone_api_session!(user, transport: "bearer") ]
      set_phone_switch!(false)
      set_phone_switch!(false) # no transition
      set_phone_switch!(true)
      expect(phone_switch).to include("enabled" => true, "generation" => 2)
      expect(sessions.map { |s| s.reload.revoked_reason }).to eq(%w[feature_disabled feature_disabled])
      expect(switch_events.map { |e| e.values_at("change", "generation_before", "generation_after", "revoked_count") })
        .to eq([ [ "initialized", nil, 1, 0 ], [ "enabled", 1, 1, 0 ], [ "disabled", 1, 2, 2 ], [ "enabled", 2, 2, 0 ] ])
    end

    it "records who and why, and says so when it was not told" do
      create_phone_switch!
      expect(switch_events.last).to include("operator" => "direct_sql", "reason" => "not given", "actor_id" => nil)
      phone_sql("SET LOCAL workpulse.operator = 'ops'; SET LOCAL workpulse.change_reason = 'pilot'; SET LOCAL workpulse.actor_id = '42'")
      set_phone_switch!(true)
      expect(switch_events.last).to include("operator" => "ops", "reason" => "pilot", "actor_id" => 42)
      phone_sql("SET LOCAL workpulse.actor_id = 'not a number'")
      set_phone_switch!(false)
      expect(switch_events.last["actor_id"]).to be_nil
    end

    it "refuses every direct write of the generation, the timestamp or the key, and deletion" do
      create_phone_switch!(enabled: true)
      expect_refused(/maintained by the database/) { phone_sql("UPDATE phone_sign_in_switch SET generation = generation + 1") }
      expect_refused(/maintained by the database/) { phone_sql("UPDATE phone_sign_in_switch SET generation = 0") }
      expect_refused(/maintained by the database/) { phone_sql("UPDATE phone_sign_in_switch SET enabled = false, generation = 9") }
      expect_refused(/changed_at is maintained/) { phone_sql("UPDATE phone_sign_in_switch SET changed_at = '2000-01-01'") }
      expect_refused(/cannot be deleted/) { phone_sql("DELETE FROM phone_sign_in_switch") }
      expect(phone_switch).to include("enabled" => true, "generation" => 1)
    end

    it "is re-created above every generation still stored anywhere (T76)" do
      create_phone_switch!(enabled: true)
      phone_api_session!(user, feature: 6)
      phone_sql("ALTER TABLE phone_sign_in_switch DISABLE TRIGGER zz_phone_sign_in_switch_before")
      phone_sql("DELETE FROM phone_sign_in_switch")
      phone_sql("ALTER TABLE phone_sign_in_switch ENABLE TRIGGER zz_phone_sign_in_switch_before")
      create_phone_switch!
      expect(phone_switch).to include("enabled" => false, "generation" => 7)
    end
  end

  describe "direct writes (T55, T67, T77, T78)" do
    it "refuses a generation written by a statement, alone or with a real change" do
      [ "phone_session_generation + 1", "phone_session_generation - 1", "NULL", "9" ].each do |value|
        expect_refused(/maintained by the database/) { update_user("phone_session_generation = #{value}") }
        expect_refused(/maintained by the database/) { update_business("phone_session_generation = #{value}") }
      end
      expect_refused(/maintained by the database/) { update_user("phone_number = '+201009999999', phone_session_generation = 2") }
      update_user("phone_session_generation = phone_session_generation")
      expect(phone_generation(user)).to eq(1)
    end

    it "refuses a new user or business that does not start at 1" do
      expect_refused(/starts at 1/) { phone_sql("INSERT INTO businesses (name, phone_session_generation, created_at, updated_at) VALUES ('B', 5, now(), now())") }
      expect_refused(/starts at 1/) { phone_sql("INSERT INTO users (first_name, phone_session_generation, created_at, updated_at) VALUES ('U', 5, now(), now())") }
    end

    it "refuses direct inserts, updates and deletes of every event table" do
      create_phone_switch!
      update_user("phone_number = '+201009999999'")
      update_business("active = false")
      { "phone_sign_in_switch_events" => "(change, enabled_after, generation_after, operator, reason, revoked_count, created_at) VALUES ('initialized', false, 1, 'x', 'x', 0, now())",
        "phone_session_generation_events" => "(business_id, generation_before, generation_after, cause, revoked_count, created_at) VALUES (#{business.id}, 1, 2, 'feature_disabled', 0, now())",
        "user_phone_session_generation_events" => "(user_id, generation_before, generation_after, cause, revoked_count, created_at) VALUES (#{user.id}, 1, 2, 'phone_trust_lost', 0, now())"
      }.each do |table, row|
        # Stops accidents, not a hostile role that may create its own triggers (SR-6, R26).
        expect_refused(/written only by the database/) { phone_sql("INSERT INTO #{table} #{row}") }
        expect_refused(/append-only|restrict/i) { phone_sql("UPDATE #{table} SET revoked_count = 5") }
        expect_refused(/append-only|restrict/i) { phone_sql("DELETE FROM #{table}") }
      end
    end

    it "keeps the user event table free of phone data (T64)" do
      expect(ActiveRecord::Base.connection.columns("user_phone_session_generation_events").map(&:name))
        .to match_array(%w[id user_id generation_before generation_after cause revoked_count created_at])
      update_user("phone_number = '+201009999999'")
      row = ActiveRecord::Base.connection.select_one("SELECT * FROM user_phone_session_generation_events").values.join(" ")
      expect(row).not_to include("201009999999", "201001234567")
    end

    it "refuses to change the binding of a session" do
      create_phone_switch!
      session = phone_api_session!(user)
      [ "sign_in_method = NULL, feature_generation = NULL, business_generation = NULL, user_generation = NULL, transport = 'bearer'",
        "transport = 'bearer'", "feature_generation = 9", "business_generation = 9", "user_generation = 9" ].each do |assignments|
        expect_refused(/binding is immutable/) { phone_sql("UPDATE api_sessions SET #{assignments} WHERE id = ?", session.id) }
      end
      phone_sql("UPDATE api_sessions SET last_used_at = now() WHERE id = ?", session.id)
    end

    it "refuses to change the binding of a challenge, and binds real phone sign-in challenges only (T81)" do
      insert = lambda do |channel:, decoy:, generations:|
        phone_sql(<<~SQL.squish, SecureRandom.uuid, channel, SecureRandom.hex, SecureRandom.hex, decoy, *generations)
          INSERT INTO verification_challenges (public_id, purpose, channel, destination_digest, supersede_key_digest, destination_hint,
            last_sent_at, created_at, updated_at, decoy, feature_generation, business_generation, user_generation)
          VALUES (?, 'sign_in', ?, ?, ?, 'x', now(), now(), now(), ?, ?, ?, ?)
        SQL
      end
      none = [ nil, nil, nil ]
      insert.call(channel: "whatsapp", decoy: false, generations: [ 1, 1, 1 ])
      insert.call(channel: "whatsapp", decoy: true, generations: none)
      insert.call(channel: "email", decoy: false, generations: none)
      # §2.12 / M-P2: a real phone code may be unbound (no subject, business or generations); partial bindings
      # stay refused (spec/db/phone_otp_unbound_challenges_migration_spec.rb covers subject and business).
      insert.call(channel: "sms", decoy: false, generations: none)
      [ [ "sms", false, [ 1, 1, nil ] ], [ "sms", false, [ nil, nil, 1 ] ], [ "sms", true, [ 1, 1, 1 ] ], [ "sms", true, [ nil, 1, nil ] ],
        [ "email", false, [ 1, 1, 1 ] ], [ "sms", false, [ 0, 1, 1 ] ] ].each do |channel, decoy, generations|
        expect_refused(/verification_challenges_.*generations/) { insert.call(channel: channel, decoy: decoy, generations: generations) }
      end
      expect_refused(/binding is immutable/) { phone_sql("UPDATE verification_challenges SET user_generation = 2 WHERE NOT decoy AND channel = 'whatsapp'") }
    end

    it "accepts only consistent sessions (T81)" do
      insert = lambda do |method:, transport:, generations:|
        phone_sql(<<~SQL.squish, SecureRandom.uuid, user.business_id, user.id, method, transport, *generations)
          INSERT INTO api_sessions (public_id, business_id, user_id, credential_fingerprint, absolute_expires_at, idle_expires_at,
            created_at, updated_at, sign_in_method, transport, feature_generation, business_generation, user_generation)
          VALUES (?, ?, ?, 'x', now(), now(), now(), now(), ?, ?, ?, ?, ?)
        SQL
      end
      insert.call(method: nil, transport: "bearer", generations: [ nil, nil, nil ])
      insert.call(method: "phone_otp", transport: "bearer", generations: [ 1, 1, 1 ])
      [ [ nil, "cookie", [ nil, nil, nil ] ], [ "phone_otp", "cookie", [ nil, nil, nil ] ], [ "phone_otp", "cookie", [ 1, 1, nil ] ],
        [ nil, "bearer", [ 1, nil, nil ] ], [ "password", "bearer", [ nil, nil, nil ] ], [ "phone_otp", "header", [ 1, 1, 1 ] ],
        [ "phone_otp", "cookie", [ 0, 1, 1 ] ] ].each do |method, transport, generations|
        expect_refused(/api_sessions_/) { insert.call(method: method, transport: transport, generations: generations) }
      end
    end
  end

  describe "failure (T43, T58, T63)" do
    it "undoes the phone change, the advance and the revocation when the event cannot be written" do
      create_phone_switch!
      session = phone_api_session!(user)
      failing_insert_trigger!("user_phone_session_generation_events")
      expect_refused(/forced failure/) { update_user("phone_number = '+201009999999'") }
      expect { User.transaction(requires_new: true) { user.update!(phone_number: "+201009999999") } }.to raise_error(ActiveRecord::StatementInvalid)
      expect(User.where(id: user.id).pick(:phone_number)).to eq("+201001234567")
      expect(phone_generation(user)).to eq(1)
      expect(session.reload.revoked_at).to be_nil
    end

    it "undoes a business deactivation" do
      failing_insert_trigger!("phone_session_generation_events")
      expect_refused(/forced failure/) { update_business("active = false") }
      expect(business.reload.active).to be(true)
      expect(phone_generation(business)).to eq(1)
    end

    it "undoes a global disable" do
      create_phone_switch!(enabled: true)
      session = phone_api_session!(user)
      failing_insert_trigger!("phone_sign_in_switch_events")
      expect_refused(/forced failure/) { set_phone_switch!(false) }
      expect(phone_switch).to include("enabled" => true, "generation" => 1)
      expect(session.reload.revoked_at).to be_nil
    end
  end

  describe "order and catalog (T66, T68)" do
    it "judges the row as earlier triggers leave it, and refuses one that writes the generation" do
      phone_sql("CREATE FUNCTION public.spec_rewrite() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN NEW.phone_number := '+201003333333'; RETURN NEW; END; $$")
      phone_sql("CREATE TRIGGER aa_spec_rewrite BEFORE UPDATE ON users FOR EACH ROW WHEN (NEW.first_name = 'rewrite') EXECUTE FUNCTION public.spec_rewrite()")
      update_user("first_name = 'rewrite'")
      expect(user_generation_events(user)).to eq([ [ "phone_number_changed", 1, 2, 0 ] ])

      phone_sql("CREATE FUNCTION public.spec_bump() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN NEW.phone_session_generation := 50; RETURN NEW; END; $$")
      phone_sql("CREATE TRIGGER aa_spec_bump BEFORE UPDATE ON users FOR EACH ROW EXECUTE FUNCTION public.spec_bump()")
      expect_refused(/maintained by the database/) { update_user("last_name = 'x'") }
    end

    it "has enabled, row-level, not column-restricted phone triggers that sort last on their table" do
      rows = ActiveRecord::Base.connection.select_all(<<~SQL).to_a
        SELECT c.relname, t.tgname, t.tgenabled, (t.tgtype & 1) AS row_level, (t.tgtype & 2) AS before, t.tgattr::text AS columns
          FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
         WHERE NOT t.tgisinternal
           AND c.relname IN ('users', 'businesses', 'phone_sign_in_switch', 'api_sessions', 'verification_challenges')
         ORDER BY t.tgname COLLATE "C"
      SQL
      expect(rows.size).to eq(8)
      expect(rows).to all(include("tgenabled" => "O", "row_level" => 1, "columns" => ""))
      rows.group_by { |r| [ r["relname"], r["before"] ] }.each_value { |triggers| expect(triggers.last["tgname"]).to start_with("zz_") }
    end
  end
end
