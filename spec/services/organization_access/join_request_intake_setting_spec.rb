require "rails_helper"

# "Accept Employee Join Requests" (2026-12-28): the single audited writer and
# the single reader (JoinRequestIntake).
RSpec.describe OrganizationAccess::JoinRequestIntakeSetting do
  let(:business) { create(:business, phone_country: "EG") }
  let(:owner) do
    create(:user, :owner, business: business).tap { |user| business.update!(owner_id: user.id) }
  end

  def call(actor, accepting)
    OrganizationAccess::JoinRequestIntakeSetting.call(business_id: business.id, actor: actor, accepting: accepting)
  end

  it "is off for a business that never chose (no implicit default)" do
    expect(business.accepts_join_requests?).to be(false)
    expect(OrganizationAccess::JoinRequestIntake.accepting?(business)).to be(false)
  end

  it "lets the owner turn it on and off, auditing each change with the value before and after" do
    expect(call(owner, "1")).to be_ok
    expect(business.reload.accepts_join_requests?).to be(true)
    expect(OrganizationAccess::JoinRequestIntake.accepting?(business)).to be(true)

    expect(call(owner, "0")).to be_ok
    expect(business.reload.accepts_join_requests?).to be(false)

    entries = AuditLog.where(auditable: business, action: "join_request_intake_changed").order(:id)
    expect(entries.map { |e| e.changes_json["accept_join_requests"] }).to eq([ [ false, true ], [ true, false ] ])
    expect(entries.map(&:actor_id).uniq).to eq([ owner.id ])
  end

  it "reports an unchanged value without a new audit entry" do
    call(owner, true)
    expect { expect(call(owner, true).error).to eq(:unchanged) }.not_to change(AuditLog, :count)
  end

  it "lets an administrator with the registration link rights change it" do
    admin = registration_reviewer(business)
    expect(call(admin, true)).to be_ok
    expect(business.reload.accepts_join_requests?).to be(true)
  end

  it "refuses other employees, reviewers limited to some branches, and anyone from another business" do
    plain = create(:user, business: business)
    approver_without_all_branches = registration_reviewer(business, scope: "selected_branches")
    stranger = create(:user, :owner, business: create(:business))

    [ plain, approver_without_all_branches, stranger, nil ].each do |actor|
      expect(call(actor, true).error).to eq(:not_authorized)
    end
    expect(business.reload.accepts_join_requests?).to be(false)
    expect(AuditLog.where(action: "join_request_intake_changed")).to be_empty
  end

  it "refuses a value that is not an explicit on / off" do
    %w[yes on 2].push(nil).each { |value| expect(call(owner, value).error).to eq(:invalid) }
  end

  it "changes nothing when the audit entry cannot be written" do
    allow(AuditLog).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(AuditLog.new))
    expect(call(owner, true).error).to eq(:failed)
    expect(business.reload.accepts_join_requests?).to be(false)
  end

  it "touches no OTP flow switch, and no join request" do
    enable_otp_flow(business, :registration)
    request = directory_request_for(business)
    before = request.attributes

    call(owner, true)
    call(owner, false)

    expect(business.reload.otp_flow_overrides).to eq("registration" => true)
    expect(request.reload.attributes).to eq(before)
  end

  describe "the stored key" do
    it "survives other settings saves made from a copy read before the change" do
      stale = Business.find(business.id)
      call(owner, true)

      stale.update!(finance_overdue_days: 9)
      expect(business.reload.accepts_join_requests?).to be(true)
      expect(business.finance_overdue_days).to eq(9)
    end

    it "cannot be written through the settings hash" do
      business.update!(settings: (business.settings || {}).merge("accept_join_requests" => true))
      expect(business.reload.accepts_join_requests?).to be(false)

      created = create(:business, settings: { "accept_join_requests" => true })
      expect(created.reload.accepts_join_requests?).to be(false)
    end
  end

  describe OrganizationAccess::JoinRequestIntake do
    it "needs no technical prerequisite while directory contact verification is off" do
      expect(OrganizationAccess::Identity::RegistrationSubmission.directory_contact_verification?).to be(false)
      expect(described_class.technically_ready?(business)).to be(true)
    end

    it "needs the OTP registration prerequisites once contact verification is on, without the business switching them" do
      call(owner, true)
      stub_const("OrganizationAccess::Identity::RegistrationSubmission::DIRECTORY_CONTACT_VERIFICATION", true)

      expect(described_class.accepting?(business.reload)).to be(false)
      enable_otp_flow(business, :registration, :account_activation)
      expect(described_class.accepting?(business.reload)).to be(true)
    end
  end
end
