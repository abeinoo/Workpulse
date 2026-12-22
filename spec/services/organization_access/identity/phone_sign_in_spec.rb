require "rails_helper"

# Who gets a real code, and what a code is still worth when it comes back
# (docs/architecture/phone_otp_sign_in.md §5, §8.6.3, §9).
RSpec.describe OrganizationAccess::Identity::PhoneSignIn do
  include ActiveJob::TestHelper

  let(:number)   { "+201012345678" }
  let(:business) { create(:business, phone_country: "EG") }
  let(:owner)    { create(:user, :owner, business: business) }
  let(:flow)     { described_class.new }

  before { create_phone_switch!(enabled: true) }

  def holder(stored = number, status: "verified", in_business: business, **attributes)
    phone_user!(stored, status: status, business: in_business, **attributes)
  end

  def start(value = number, **options)
    result = nil
    perform_enqueued_jobs { result = flow.start(phone: value, locale: "en", **options) }
    result
  end

  def real?(value = number)
    Messaging::Adapters::Fake.clear!
    # Each case starts with no delivery history: the silent D17 destination caps
    # (deliver_code_cap_race_spec, deliver_code_job_spec) would otherwise stop
    # the sixth real code to the same number in one example.
    Messaging::Delivery.delete_all
    expect(start(value)).to be_ok
    challenge = Verification::Challenge.order(:id).last
    expect(challenge.decoy).to eq(otp_code_sent_to(value).nil?)
    !challenge.decoy
  end

  # A real code bound to an account and its generations (§2.12: only those can sign in).
  def bound?(value = number)
    expect(real?(value)).to be(true)
    challenge = Verification::Challenge.order(:id).last
    bound = !challenge.subject_id.nil?
    expect([ challenge.business_id, challenge.feature_generation, challenge.user_generation ].compact.size).to eq(bound ? 3 : 0)
    bound
  end

  # Verifies the code just sent, after `change`; the block issues a marker.
  def verify_after
    handle = start.record
    code = otp_code_sent_to(number)
    yield if block_given?
    issued = 0
    result = flow.verify(public_id: handle.public_id, otp_code: code) { issued += 1 }
    [ result, issued, Verification::Challenge.find_by(public_id: handle.public_id) ]
  end

  describe "eligibility at start" do
    it "is real and bound for a number in any trust state (legacy, verified, unverified; §2.12), stored in any equivalent form" do
      %w[legacy verified unverified].product([ number, "00201012345678", "01012345678", "201012345678" ]).each do |status, stored|
        user = holder(stored, status: status)
        expect(bound?).to be(true), "#{status} #{stored}"
        user.destroy!
      end
    end

    it "reads a national number with the business's country, not only the Egyptian forms" do
      saudi = create(:business, phone_country: "SA")
      holder("0512345678", in_business: saudi)
      expect(real?("+966512345678")).to be(true)
    end

    # §2.12: the code goes to the number whether or not an account holds it;
    # only the binding (invisible before a valid code) differs.
    it "sends a real, unbound code to a number nobody may sign in with" do
      expect(bound?).to be(false) # unknown
      { "inactive"          => -> { holder(active: false) },
        "pending"           => -> { holder.tap { |u| u.update_columns(encrypted_password: "") } },
        "inactive business" => -> { holder(in_business: create(:business, phone_country: "EG").tap { |b| b.update_column(:active, false) }) },
        "no country for a national number" => -> { holder("01012345678", in_business: create(:business, phone_country: nil)) },
        "another country"   => -> { holder("01012345678", in_business: create(:business, phone_country: "SA")) }
      }.each do |name, create_user|
        user = create_user.call
        expect(bound?).to be(false), name
        user.destroy!
      end
    end

    it "binds nobody while two active accounts hold the number, whatever the second one is (Q1)" do
      holder
      expect(bound?).to be(true)
      other = create(:business, phone_country: "EG")
      { "eligible" => {}, "unverified" => { status: "unverified" }, "in an inactive business" => {}, "pending" => {} }.each do |name, options|
        second = holder("01012345678", in_business: other, **options)
        second.update_columns(encrypted_password: "") if name == "pending"
        other.update_column(:active, name != "in an inactive business")
        expect(bound?).to be(false), name
        second.update_columns(active: false)
        expect(bound?).to be(true), "#{name}, deactivated"
        second.destroy!
      end
    end

    it "reads the account and the generations in one statement" do
      holder
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, p| statements << p[:sql] if p[:sql].match?(/"users"|phone_sign_in_switch/) }
      account = OrganizationAccess::Identity::PhoneSignInAccounts.eligible_for(number)
      expect(statements.size).to eq(1)
      expect(account.generations).to eq(feature_generation: phone_switch["generation"], business_generation: 1, user_generation: 1)
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    it "gives a decoy when the number cannot be delivered to" do
      holder
      allow(Messaging).to receive(:deliverable?).and_return(false)
      expect(real?).to be(false)
    end

    # §6.1 symmetric work: the §15.3 timing diagnostics measured the decoy path
    # skipping the deliverability check, the channel routing and the encryption of
    # the stored destination. Timing is not asserted in CI; the work is.
    it "does the same deliverability and encryption work for an unbound start as for a bound one" do
      work = lambda do |value|
        counts = Hash.new(0)
        allow(Messaging).to receive(:deliverable?).and_wrap_original { |m, *args| counts[:deliverable] += 1; m.call(*args) }
        allow(ActiveRecord::Encryption.encryptor).to receive(:encrypt).and_wrap_original { |m, *args, **kw| counts[:encrypt] += 1; m.call(*args, **kw) }
        expect(flow.start(phone: value, locale: "en")).to be_ok
        counts
      end
      unknown = work.call("+201199990000")
      holder
      real = work.call(number)

      expect(Verification::Challenge.order(:id).pluck(:decoy, :subject_id).map { |decoy, id| [ decoy, id.present? ] })
        .to eq([ [ false, false ], [ false, true ] ])
      expect(unknown).to eq(real)
      expect(real[:deliverable]).to be >= 2 # start asks, then the issue routes
      expect(real[:encrypt]).to be >= 1
    end

    # §6.1 symmetric work, second gap (§15.3.2): a number no account holds
    # skipped the per-candidate steps, about 0.5 ms at 3 and 5 threads. It now
    # rehearses them on an in-memory stand-in: no row, no extra statement,
    # nothing returned.
    it "does the same per-candidate work, in memory, for a number nobody holds" do
      accounts = OrganizationAccess::Identity::PhoneSignInAccounts
      spied = [ [ Business, :instantiate ], [ PhoneSignInSwitch, :instantiate ], [ PhoneNumber, :equivalent? ],
                [ OrganizationAccess::Identity::Destination, :canonical ],
                [ OrganizationAccess::Identity::Flags, :phone_sign_in_ready? ],
                [ OrganizationAccess::Identity::Flags, :phone_sign_in_on? ] ]
      work = lambda do |value|
        counts = Hash.new(0)
        statements = 0
        spied.each do |target, name|
          allow(target).to receive(name).and_wrap_original { |m, *args, **kw| counts[name] += 1; m.call(*args, **kw) }
        end
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
          statements += 1 unless payload[:name] == "SCHEMA" || payload[:sql].match?(/\A\s*(SAVEPOINT|RELEASE|BEGIN|COMMIT)/)
        end
        found = accounts.eligible_for(value)
        [ found, counts, statements ]
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      accounts.eligible_for(number) # warm the column template
      rows_before = [ User.count, Business.count, PhoneSignInSwitch.count ]
      nobody, unknown, unknown_statements = work.call("+201199990000")
      expect([ User.count, Business.count, PhoneSignInSwitch.count ]).to eq(rows_before)

      holder
      account, real, real_statements = work.call(number)

      expect(nobody).to be_nil
      expect(account.user).to be_persisted
      expect(unknown).to eq(real)
      expect(real.values_at(:instantiate, :canonical, :phone_sign_in_on?)).to all(be >= 1)
      expect(unknown_statements).to eq(real_statements)
      expect(real_statements).to eq(1)
    end

    it "never binds, returns or stores the stand-in, even with everything on" do
      expect { expect(bound?("+201199990000")).to be(false) }.not_to change { [ User.count, Business.count ] }
      expect(OrganizationAccess::Identity::PhoneSignInAccounts.holders("+201199990000")).to eq([])
      expect(OrganizationAccess::Identity::PhoneSignInAccounts.eligible_for("+201199990000")).to be_nil
    end

    it "gives a decoy, whatever the account, only when the number cannot be delivered to" do
      allow(Messaging).to receive(:deliverable?).and_return(false)
      expect(real?("+201199990000")).to be(false)
      holder
      expect(real?).to be(false)
    end

    it "supersedes the previous challenge of the same number, real or decoy" do
      2.times { start }
      holder
      2.times { start }
      expect(Verification::Challenge.order(:id).pluck(:status, :cancel_reason))
        .to eq([ %w[cancelled superseded] ] * 3 + [ [ "pending", nil ] ])
    end
  end

  describe "binding to the generations (T50, T51, T52)" do
    changes = {
      "the global switch goes off and on" => ->(_) { set_phone_switch!(false) && set_phone_switch!(true) },
      "the override goes off and on (service)" => lambda { |_|
        [ false, true ].each { |v| OrganizationAccess::Identity::Flags.set!(business: business.reload, flow: :phone_sign_in, value: v, actor: owner) }
      },
      "the override goes off and on (SQL)" => lambda { |_|
        [ false, true ].each { |v| phone_sql("UPDATE businesses SET settings = ? WHERE id = ?", { otp_flows: { phone_sign_in: v } }.to_json, business.id) }
      },
      "the business is deactivated and reactivated" => ->(_) { [ false, true ].each { |v| business.update_column(:active, v) } },
      "the number changes and changes back (SQL)" => lambda { |user|
        [ "+201000000001", number ].each { |v| phone_sql("UPDATE users SET phone_number = ? WHERE id = ?", v, user.id) }
      },
      "the trust is lost and regained (SQL)" => lambda { |user|
        %w[unverified verified].each { |v| phone_sql("UPDATE users SET phone_number_status = ? WHERE id = ?", v, user.id) }
      }
    }
    changes.each do |name, change|
      it "refuses a correct code issued before #{name}, and accepts a new one" do
        user = holder
        result, issued, challenge = verify_after { instance_exec(user, &change) }
        expect(result.error).to eq(:invalid)
        expect(issued).to eq(0)
        expect(challenge).to have_attributes(status: "cancelled", cancel_reason: "generation_changed", destination: nil)

        result, issued, = verify_after
        expect(result).to be_ok
        expect(issued).to eq(1)
      end
    end

    it "control: without the comparison the old code would sign in" do
      holder
      allow_any_instance_of(described_class).to receive(:generations_current?).and_return(true)
      result, = verify_after { set_phone_switch!(false) && set_phone_switch!(true) }
      expect(result).to be_ok
    end
  end

  describe "eligibility lost while the generations stand (§9)" do
    # §2.12: after a valid code the outcome of the proven number is answered.
    it "consumes the proof, issues nothing and answers the account outcome" do
      user = holder
      { "deactivated"    => [ :account_inactive, -> { user.update_columns(active: false) } ],
        "password removed" => [ :account_pending_activation, -> { user.update_columns(active: true, encrypted_password: "") } ],
        "a second holder" => [ :account_unavailable, lambda {
          user.update_columns(encrypted_password: "x")
          holder("01012345678", in_business: create(:business, phone_country: "EG"))
        } ]
      }.each do |name, (outcome, change)|
        User.where(phone_number: "01012345678").destroy_all
        user.update_columns(active: true, encrypted_password: "x")
        result, issued, challenge = verify_after(&change)
        expect([ result.error, issued, challenge.status ]).to eq([ outcome, 0, "consumed" ]), name
      end
    end

    it "logs the outcome with no number and no code" do
      lines = []
      allow(Rails.logger).to receive(:info) { |line| lines << line.to_s }
      user = holder
      verify_after
      line = lines.grep(/phone_sign_in\.verified/).sole
      expect(JSON.parse(line)).to eq("event" => "phone_sign_in.verified", "outcome" => "signed_in", "user_id" => user.id)
    end
  end

  # Owner decision 2026-12-22 (§2.12): the phone is proven first, the account decided after.
  describe "after a valid code (§2.12)" do
    def verify_with_generations(value = number)
      handle = start(value).record
      code = otp_code_sent_to(value)
      yield if block_given?
      seen = []
      result = flow.verify(public_id: handle.public_id, otp_code: code) { |user, generations| seen << [ user.id, generations ] }
      [ result, seen, Verification::Challenge.find_by(public_id: handle.public_id) ]
    end

    it "answers :no_account for a number nobody holds, consumes the code and creates nothing" do
      expect do
        result, seen, challenge = verify_with_generations("+201199990000")
        expect([ result.ok?, result.error, result.record, seen, challenge.status ]).to eq([ false, :no_account, nil, [], "consumed" ])
      end.not_to change { [ User.count, Business.count, ApiSession.count, RegistrationRequest.count ] }
    end

    it "never signs in with an unbound code, even when the number has an eligible account by then" do
      result, seen, challenge = verify_with_generations { holder }
      expect([ result.error, seen, challenge.status ]).to eq([ :invalid, [], "consumed" ])
      result, seen, = verify_with_generations
      expect(result).to be_ok
      expect(seen.size).to eq(1)
    end

    it "makes an unverified number verified in the transaction that signs in, and binds the session to the new user generation" do
      user = holder(status: "unverified")
      result, seen, challenge = verify_with_generations
      expect(result).to be_ok
      expect(challenge.status).to eq("consumed")
      expect(User.find(user.id)).to have_attributes(phone_number_status: "verified", phone_number_verified_at: be_present)
      expect(user_generation_events(user).map(&:first)).to eq([ "phone_trust_gained" ])
      expect(seen).to eq([ [ user.id, { feature_generation: phone_switch["generation"], business_generation: 1, user_generation: 2 } ] ])
      expect(phone_generation(user)).to eq(2)
    end

    it "promotes legacy without moving the generation, and leaves a verified number's time untouched" do
      legacy = holder(status: "legacy")
      result, seen = verify_with_generations
      expect(result).to be_ok
      expect(User.find(legacy.id)).to have_attributes(phone_number_status: "verified", phone_number_verified_at: be_present)
      expect(user_generation_events(legacy)).to be_empty # legacy → verified does not advance (§2.7)
      expect(seen.first.last[:user_generation]).to eq(phone_generation(legacy))
      legacy.destroy!

      verified = holder(status: "verified", phone_number_verified_at: 3.days.ago.change(usec: 0))
      expect { expect(verify_with_generations.first).to be_ok }.not_to(change { User.find(verified.id).phone_number_verified_at })
      expect(user_generation_events(verified)).to be_empty
    end

    it "never promotes on a wrong, locked, expired, reused or other-purpose code, nor when issuing fails" do
      user = holder(status: "unverified")
      unverified = -> { expect(User.find(user.id).phone_number_status).to eq("unverified") }

      handle = start.record
      5.times { flow.verify(public_id: handle.public_id, otp_code: "000000") { raise "never" } }
      expect(flow.verify(public_id: handle.public_id, otp_code: otp_code_sent_to(number)) { raise "never" }.error).to eq(:locked)
      unverified.call

      handle = start.record
      code = otp_code_sent_to(number)
      travel(Verification::Policy.validity("whatsapp", "sign_in") + 1.second) do
        expect(flow.verify(public_id: handle.public_id, otp_code: code) { raise "never" }.error).to eq(:invalid)
      end
      unverified.call

      handle = start.record
      code = otp_code_sent_to(number)
      expect { flow.verify(public_id: handle.public_id, otp_code: code) { raise "stopped" } }.to raise_error("stopped")
      unverified.call # rolled back with the session

      activation = Verification.issue(purpose: "account_activation", channel: "whatsapp", destination: number, locale: "en",
                                      subject: user).record
      expect(flow.verify(public_id: activation.public_id, otp_code: "123456") { raise "never" }.error).to eq(:not_found)
      unverified.call

      handle = start.record
      code = otp_code_sent_to(number)
      expect(flow.verify(public_id: handle.public_id, otp_code: code) { :session }).to be_ok
      expect(flow.verify(public_id: handle.public_id, otp_code: code) { raise "never" }.error).to eq(:invalid)
      expect(User.find(user.id).phone_number_status).to eq("verified")
    end

    it "answers :account_unavailable for an inactive business or a business with the flow off, and signs nobody in" do
      user = holder
      { "inactive business" => -> { business.update_column(:active, false) },
        "flow off" => -> { OrganizationAccess::Identity::Flags.set!(business: business.reload, flow: :phone_sign_in, value: false, actor: owner) } }
        .each do |name, change|
          business.update_column(:active, true)
          change.call
          result, seen, = verify_with_generations
          expect([ result.error, result.record&.id, seen ]).to eq([ :account_unavailable, user.id, [] ]), name
          OrganizationAccess::Identity::Flags.set!(business: business.reload, flow: :phone_sign_in, value: nil, actor: owner)
        end
    end

    it "never picks one of several holders: :account_unavailable, no account named" do
      holder
      holder("01012345678", in_business: create(:business, phone_country: "EG"))
      result, seen, = verify_with_generations
      expect([ result.error, result.record, seen ]).to eq([ :account_unavailable, nil, [] ])
    end
  end

  it "leaves the code spent and issues nothing when issuing fails (T95)" do
    holder
    handle = start.record
    code = otp_code_sent_to(number)
    expect { flow.verify(public_id: handle.public_id, otp_code: code) { raise "stopped" } }.to raise_error("stopped")
    expect(Verification::Challenge.last).to have_attributes(status: "verified", attempts_count: 1)
    expect(flow.verify(public_id: handle.public_id, otp_code: code) { :session }.error).to eq(:invalid)
  end

  it "runs the second transaction only after a correct code (T59)" do
    holder
    real = start.record
    decoy = start("+201055555555").record
    expect(flow).not_to receive(:complete)
    [ real, decoy ].each { |handle| expect(flow.verify(public_id: handle.public_id, otp_code: "12") { }.error).to eq(:invalid) }
  end

  it "may still deliver a message already queued when the feature goes off; its code is worthless (T93)" do
    holder
    handle = flow.start(phone: number, locale: "en").record
    set_phone_switch!(false)
    perform_enqueued_jobs
    code = otp_code_sent_to(number)
    set_phone_switch!(true)
    expect(flow.verify(public_id: handle.public_id, otp_code: code) { :session }.error).to eq(:invalid)
  end

  it "keeps email sign-in disclosing delivery, and masks only the phone kind" do
    email = Verification.issue(purpose: "sign_in", channel: "email", destination: "a@example.com", locale: "en").record
    perform_enqueued_jobs { Verification::DeliverCodeJob.perform_later(Verification::Challenge.last.id) }
    expect(Verification.handle(public_id: email.public_id, purpose: "sign_in").delivery_state).to eq("submitted")
    holder
    phone = start.record
    expect(Verification::Challenge.last.delivery_state).to eq("submitted")
    expect(Verification.handle(public_id: phone.public_id, purpose: "sign_in").delivery_state).to eq("queued")
    travel 11.minutes
    expect(Verification.verify(public_id: email.public_id, purpose: "sign_in", otp_code: "123456").error).to eq(:expired)
    expect(Verification.verify(public_id: phone.public_id, purpose: "sign_in", otp_code: "123456").error).to eq(:invalid)
  end
end
