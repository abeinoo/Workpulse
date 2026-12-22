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
    expect(start(value)).to be_ok
    challenge = Verification::Challenge.order(:id).last
    expect(challenge.decoy).to eq(otp_code_sent_to(value).nil?)
    !challenge.decoy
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
    it "is real for a trusted number (legacy or verified), stored in any equivalent form" do
      [ number, "00201012345678", "01012345678", "201012345678" ].each do |stored|
        user = holder(stored, status: "legacy")
        expect(real?).to be(true), stored
        user.destroy!
      end
    end

    it "reads a national number with the business's country, not only the Egyptian forms" do
      saudi = create(:business, phone_country: "SA")
      holder("0512345678", in_business: saudi)
      expect(real?("+966512345678")).to be(true)
    end

    it "is a decoy for a number nobody may sign in with" do
      expect(real?).to be(false) # unknown
      { "unverified"        => -> { holder(status: "unverified") },
        "inactive"          => -> { holder(active: false) },
        "pending"           => -> { holder.tap { |u| u.update_columns(encrypted_password: "") } },
        "inactive business" => -> { holder(in_business: create(:business, phone_country: "EG").tap { |b| b.update_column(:active, false) }) },
        "no country for a national number" => -> { holder("01012345678", in_business: create(:business, phone_country: nil)) },
        "another country"   => -> { holder("01012345678", in_business: create(:business, phone_country: "SA")) }
      }.each do |name, create_user|
        user = create_user.call
        expect(real?).to be(false), name
        user.destroy!
      end
    end

    it "is a decoy for everybody while two active accounts hold the number, whatever the second one is (Q1)" do
      holder
      expect(real?).to be(true)
      other = create(:business, phone_country: "EG")
      { "eligible" => {}, "unverified" => { status: "unverified" }, "in an inactive business" => {}, "pending" => {} }.each do |name, options|
        second = holder("01012345678", in_business: other, **options)
        second.update_columns(encrypted_password: "") if name == "pending"
        other.update_column(:active, name != "in an inactive business")
        expect(real?).to be(false), name
        second.update_columns(active: false)
        expect(real?).to be(true), "#{name}, deactivated"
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
    it "does the same deliverability and encryption work for a decoy as for a real start" do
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

      expect(Verification::Challenge.order(:id).pluck(:decoy)).to eq([ true, false ])
      expect(unknown).to eq(real)
      expect(real[:deliverable]).to be >= 2 # start asks, then the issue routes
      expect(real[:encrypt]).to be >= 1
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
    it "consumes the proof and issues nothing" do
      user = holder
      { "deactivated"    => -> { user.update_columns(active: false) },
        "password removed" => -> { user.update_columns(active: true, encrypted_password: "") },
        "a second holder" => lambda {
          user.update_columns(encrypted_password: "x")
          holder("01012345678", in_business: create(:business, phone_country: "EG"))
        }
      }.each do |name, change|
        User.where(phone_number: "01012345678").destroy_all
        user.update_columns(active: true, encrypted_password: "x")
        result, issued, challenge = verify_after(&change)
        expect([ result.error, issued, challenge.status ]).to eq([ :invalid, 0, "consumed" ]), name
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
