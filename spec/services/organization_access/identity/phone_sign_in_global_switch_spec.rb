require "rails_helper"
require "rake"

# The operator's controls (docs/architecture/phone_otp_sign_in.md §7.2, R15, R26, SR-31).
RSpec.describe OrganizationAccess::Identity::PhoneSignInGlobalSwitch do
  let(:operator) { described_class.new(operator: "Sam Operator", reason: "pilot", actor_id: "42") }

  before { create_phone_switch! }

  def last_event = switch_events.last

  it "enables and disables, recording who and why" do
    before = phone_switch["generation"]
    expect(operator.enable!).to have_attributes(enabled: true, generation: before)
    expect(last_event).to include("change" => "enabled", "operator" => "Sam Operator", "reason" => "pilot", "actor_id" => 42)
    expect(operator.disable!).to have_attributes(enabled: false, generation: before + 1)
    expect(last_event).to include("change" => "disabled", "operator" => "Sam Operator")
  end

  it "changes nothing when it is already in that state" do
    expect { operator.disable! }.not_to(change { [ phone_switch, switch_events.size ] })
  end

  it "ends every session and leaves the switch as it was, on or off (T96)" do
    user = phone_user!("+201012345678", status: "verified", business: create(:business, phone_country: "EG"))
    [ false, true ].each do |enabled|
      set_phone_switch!(enabled)
      session = phone_api_session!(user)
      generation = phone_switch["generation"]
      expect(operator.end_all_sessions!).to have_attributes(enabled: enabled, generation: generation + 1)
      expect(session.reload.revoked_reason).to eq("feature_disabled")
      expect(switch_events.last(2).map { |e| e["change"] }).to eq(enabled ? %w[disabled enabled] : %w[enabled disabled])
    end
  end

  it "needs an operator and a reason" do
    expect { described_class.new(operator: "", reason: "x") }.to raise_error(ArgumentError, /OPERATOR/)
    expect { described_class.new(operator: "x", reason: " ") }.to raise_error(ArgumentError, /REASON/)
  end

  it "refuses to enable without encryption, and still disables (T46)" do
    operator.enable!
    allow(EncryptionReadiness).to receive(:missing).and_return([ :primary_key ])
    expect(operator.disable!.enabled).to be(false)
    expect { operator.enable! }.to raise_error(described_class::Refused, /primary_key/)
    expect(phone_switch["enabled"]).to be(false)
  end

  it "says so when the row is missing" do
    phone_sql("ALTER TABLE phone_sign_in_switch DISABLE TRIGGER USER")
    phone_sql("DELETE FROM phone_sign_in_switch")
    phone_sql("ALTER TABLE phone_sign_in_switch ENABLE TRIGGER USER")
    expect { operator.enable! }.to raise_error(described_class::Refused, /missing/)
  end

  # R26: the throw-away and CI databases connect as a superuser, like production today.
  describe "database role protection" do
    let(:guards) { OrganizationAccess::Identity::PhoneSignInDatabaseGuards }
    let(:production) { "production".inquiry }

    before { allow(Rails).to receive(:env).and_return(production) }

    it "refuses to switch on in production while the role can disable the triggers" do
      expect { operator.enable! }.to raise_error(guards::NotProtected, /R26/)
      expect(phone_switch["enabled"]).to be(false)

      business = create(:business)
      owner = create(:user, :owner, business: business)
      set = ->(value) { OrganizationAccess::Identity::Flags.set!(business: business, flow: :phone_sign_in, value: value, actor: owner) }
      expect { set.call(true) }.to raise_error(guards::NotProtected)
      expect(business.reload.otp_flow_overrides).to eq({})
      set.call(false)
      expect(business.reload.otp_flow_overrides).to eq("phone_sign_in" => false)
      expect { operator.disable! }.not_to raise_error
    end

    it "allows a role that neither owns the tables nor can become a superuser" do
      connection = ApplicationRecord.connection
      connection.execute("CREATE ROLE phone_app_probe NOLOGIN")
      connection.execute("SET LOCAL ROLE phone_app_probe")
      expect(guards.bypasses).to be_empty
      expect { guards.check! }.not_to raise_error
      connection.execute("RESET ROLE")

      connection.execute("ALTER TABLE phone_sign_in_switch_events OWNER TO phone_app_probe")
      connection.execute("SET LOCAL ROLE phone_app_probe")
      expect(guards.bypasses).to eq([ "it owns phone_sign_in_switch_events" ])
    ensure
      connection.execute("RESET ROLE")
    end
  end

  describe "bin/rails otp:phone_sign_in:*" do
    around do |example|
      original = Rake.application
      Rake.application = Rake::Application.new
      Rake::Task.define_task(:environment)
      load Rails.root.join("lib/tasks/otp.rake")
      example.run
    ensure
      Rake.application = original
      ENV.delete("OPERATOR")
      ENV.delete("REASON")
    end

    def run(task) = Rake::Task["otp:phone_sign_in:#{task}"].tap(&:reenable).invoke

    it "says the global disable stops every business, overrides included (SR-31 resolved by D4)" do
      enable_otp_flow(create(:business, name: "Pilot"), :phone_sign_in)
      kept_out = create(:business, name: "Kept out")
      kept_out.assign_otp_flow_override("phone_sign_in", false)
      kept_out.save!
      ENV.update("OPERATOR" => "Sam", "REASON" => "stop")
      expect { run("enable") }.to output(/ON \(generation.*\n.*kept out by their own override OFF: #{kept_out.id} Kept out\.\n\z/).to_stdout
      expect { run("disable") }.to output(/OFF \(generation.*\nOff for every business: no override reaches past the global switch\.\n\z/).to_stdout
      expect { run("end_all_sessions") }.to output(/before this moment is invalid/).to_stdout
      expect { run("status") }.to output(/CAN BYPASS THE GUARDS/).to_stdout
      ENV.delete("REASON")
      expect { run("disable") }.to raise_error(ArgumentError, /REASON/)
    end
  end
end
