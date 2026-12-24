require "rails_helper"

RSpec.describe OrganizationAccess::Identity::Flags do
  let(:business) { create(:business) }
  let(:owner) { create(:user, :owner, business: business) }

  it "keeps every flow off globally (config/otp.yml)" do
    raw = YAML.load_file(Rails.root.join("config/otp.yml"), aliases: true)
    expect(raw.dig("shared", "flows").values).to all(be(false))
    %w[development test production].each { |env| expect(raw.dig(env, "flows")).to be_nil }
    described_class::FLOWS.each { |flow| expect(described_class.enabled?(flow, business: business)).to be(false) }
  end

  it "enables a flow per business through the audited override" do
    described_class.set!(business: business, flow: :contact_verification, value: true, actor: owner)
    expect(described_class.enabled?(:contact_verification, business: business.reload)).to be(true)
    expect(described_class.enabled?(:contact_verification, business: create(:business))).to be(false)
    expect(AuditLog.where(action: "otp_flow_changed", auditable: business).count).to eq(1)
  end

  it "requires an owner of that business as actor" do
    staff = create(:user, business: business)
    expect { described_class.set!(business: business, flow: :registration, value: true, actor: staff) }
      .to raise_error(ArgumentError)
    other_owner = create(:user, :owner)
    expect { described_class.set!(business: business, flow: :registration, value: true, actor: other_owner) }
      .to raise_error(ArgumentError)
  end

  it "is not effective without a live channel (D1)" do
    enable_otp_flow(business, :password_recovery)
    allow(Messaging).to receive(:live?).and_return(false)
    expect(described_class.enabled?(:password_recovery, business: business)).to be(false)
  end

  it "survives an ordinary settings save and cannot be forged through one" do
    enable_otp_flow(business, :registration)
    stale = Business.find(business.id)
    stale.update!(timezone: "Africa/Cairo")
    expect(business.reload.otp_flow_overrides).to eq("registration" => true)

    forged = Business.find(business.id)
    forged.settings = (forged.settings || {}).merge("otp_flows" => { "contact_change" => true })
    forged.save!
    expect(business.reload.otp_flow_overrides).to eq("registration" => true)
  end

  # The anonymous Work Pulse sign-in / registration pages (2026-12-21): a live
  # channel alone (the email channel for 3asb email sign-in) must not offer activation.
  describe ".activation_offered?" do
    before { allow(described_class).to receive(:global).and_call_original }

    it "is false without a live channel, whatever the switches" do
      allow(described_class).to receive(:live_channels).and_return([])
      allow(described_class).to receive(:global).with(:account_activation).and_return(true)
      expect(described_class.activation_offered?).to be(false)
    end

    it "is false with a live channel while activation is off globally and for every business" do
      allow(described_class).to receive(:live_channels).and_return(%w[email])
      described_class.set!(business: business, flow: :registration, value: true, actor: owner) # another flow only
      expect(described_class.activation_offered?).to be(false)
    end

    it "is true with a live channel and activation switched on globally" do
      allow(described_class).to receive(:live_channels).and_return(%w[email])
      allow(described_class).to receive(:global).with(:account_activation).and_return(true)
      expect(described_class.activation_offered?).to be(true)
    end

    it "is true with a live channel and activation switched on for one business" do
      allow(described_class).to receive(:live_channels).and_return(%w[email])
      described_class.set!(business: business, flow: :account_activation, value: true, actor: owner)
      expect(described_class.activation_offered?).to be(true)
      described_class.set!(business: business.reload, flow: :account_activation, value: false, actor: owner)
      expect(described_class.activation_offered?).to be(false)
    end
  end

  # Phone sign-in: the global default is the database switch
  # (docs/architecture/phone_otp_sign_in.md §7).
  describe "phone_sign_in" do
    def override(value)
      described_class.set!(business: business.reload, flow: :phone_sign_in, value: value, actor: owner)
      business.reload
    end

    def on? = described_class.enabled?(:phone_sign_in, business: business)

    it "follows the switch, read again every time; an override can only keep a business out (D4)" do
      create_phone_switch!
      expect(on?).to be(false)
      set_phone_switch!(true)
      expect(on?).to be(true)
      override(false)
      expect(on?).to be(false)
      override(true)
      expect(on?).to be(true)
      set_phone_switch!(false)
      expect(on?).to be(false) # the global OFF wins over an override ON
      override(nil)
      expect(on?).to be(false)
      set_phone_switch!(true)
      expect(on?).to be(true)
    end

    # Owner decision D4 (2026-12-24): no per-business override can enable phone
    # sign-in while the global switch is OFF or missing — every combination.
    [ :missing, false ].product([ nil, true, false ]).each do |switch_state, value|
      it "is off with the switch #{switch_state} and the override #{value.inspect}, and is not offered (D4)" do
        create_phone_switch! unless switch_state == :missing
        override(value) unless value.nil?
        enable_otp_flow(create(:business), :phone_sign_in) # an override ON elsewhere too
        expect(on?).to be(false)
        expect(described_class.switched_on?(:phone_sign_in, business)).to be(false)
        expect(described_class.phone_sign_in_on?(business, PhoneSignInSwitch.current)).to be(false)
        expect(described_class.phone_sign_in_offered?).to be(false)
      end
    end

    it "is off for everybody without the switch row, override on included (T44)" do
      override(true)
      expect(on?).to be(false)
      expect(described_class.global(:phone_sign_in)).to be(false)
      expect(described_class.phone_sign_in_offered?).to be(false)
    end

    it "ignores config/otp.yml, which must not name it" do
      allow(described_class).to receive(:config).and_return(flows: { phone_sign_in: true })
      create_phone_switch!
      expect(on?).to be(false)
      expect(File.read(Rails.root.join("config/otp.yml"))).not_to include("phone_sign_in")
    end

    it "needs a live phone channel: email alone is not enough" do
      create_phone_switch!(enabled: true)
      allow(Messaging).to receive(:live?) { |channel| channel.to_s == "email" }
      expect(on?).to be(false)
      expect(described_class.phone_sign_in_offered?).to be(false)
    end

    it "is offered only while the global switch is on, never by an override (D4)" do
      create_phone_switch!
      expect(described_class.phone_sign_in_offered?).to be(false)
      override(true)
      expect(described_class.phone_sign_in_offered?).to be(false)
      set_phone_switch!(true)
      expect(described_class.phone_sign_in_offered?).to be(true)
      override(false)
      expect(described_class.phone_sign_in_offered?).to be(true) # a property of the deployment (§7.2)
      set_phone_switch!(false)
      expect(described_class.phone_sign_in_offered?).to be(false)
    end

    it "revokes the business's phone sessions with the audited change (T31)" do
      create_phone_switch!(enabled: true)
      session = phone_api_session!(phone_user!("+201012345678", status: "verified", business: business))
      override(false)
      expect(session.reload.revoked_reason).to eq("feature_disabled")
      expect(AuditLog.where(action: "otp_flow_changed", auditable: business).sole.actor).to eq(owner)
    end

    it "keeps a stored OFF when another flow changes" do
      override(false)
      described_class.set!(business: business, flow: :registration, value: true, actor: owner)
      expect(business.reload.otp_flow_overrides).to eq("phone_sign_in" => false, "registration" => true)
    end

    it "control: a release that does not know the name drops the stored OFF (SR-21, T97)" do
      override(false)
      stub_const("#{described_class}::FLOWS", described_class::FLOWS - [ "phone_sign_in" ])
      described_class.set!(business: business, flow: :registration, value: true, actor: owner)
      expect(Business.where(id: business.id).pick(:settings)["otp_flows"]).to eq("registration" => true)
    end
  end

  it "drops otp_flows from a brand-new business's settings" do
    created = create(:business, settings: { "otp_flows" => { "registration" => true } })
    expect(created.reload.otp_flow_overrides).to eq({})
  end
end
