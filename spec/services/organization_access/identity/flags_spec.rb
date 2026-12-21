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

  # Compatibility release (docs/architecture/phone_otp_implementation_plan.md §4.1): the
  # name is known, the flow is off for everybody and nobody can switch it on.
  describe "phone_sign_in" do
    # A value a later release stored; this release cannot write it.
    def store_override(value)
      settings = (business.settings || {}).merge("otp_flows" => { "phone_sign_in" => value })
      Business.where(id: business.id).update_all([ "settings = ?", settings.to_json ])
      business.reload
    end

    it "keeps a stored OFF when another flow changes" do
      store_override(false)
      described_class.set!(business: business, flow: :registration, value: true, actor: owner)
      expect(business.reload.otp_flow_overrides).to eq("phone_sign_in" => false, "registration" => true)
    end

    it "control: a release that does not know the name drops the stored OFF" do
      store_override(false)
      stub_const("#{described_class}::FLOWS", described_class::FLOWS - [ "phone_sign_in" ])
      described_class.set!(business: business, flow: :registration, value: true, actor: owner)
      expect(JSON.parse(Business.where(id: business.id).pick(Arel.sql("settings::text")))["otp_flows"])
        .to eq("registration" => true)
    end

    it "is off whatever an override or the configuration says" do
      store_override(true)
      allow(described_class).to receive(:config).and_return(flows: { phone_sign_in: true })
      expect(described_class.global(:phone_sign_in)).to be(false)
      expect(described_class.switched_on?(:phone_sign_in, business)).to be(false)
      expect(described_class.enabled?(:phone_sign_in, business: business)).to be(false)
    end

    it "accepts OFF and unset, and refuses ON without a change or an audit entry" do
      described_class.set!(business: business, flow: :phone_sign_in, value: false, actor: owner)
      expect(business.reload.otp_flow_overrides).to eq("phone_sign_in" => false)

      expect { described_class.set!(business: business, flow: :phone_sign_in, value: true, actor: owner) }
        .to raise_error(ArgumentError, /cannot be switched on/)
        .and not_change { AuditLog.where(action: "otp_flow_changed").count }
      expect(business.reload.otp_flow_overrides).to eq("phone_sign_in" => false)

      described_class.set!(business: business, flow: :phone_sign_in, value: nil, actor: owner)
      expect(business.reload.otp_flow_overrides).to eq({})
    end
  end

  it "drops otp_flows from a brand-new business's settings" do
    created = create(:business, settings: { "otp_flows" => { "registration" => true } })
    expect(created.reload.otp_flow_overrides).to eq({})
  end
end
