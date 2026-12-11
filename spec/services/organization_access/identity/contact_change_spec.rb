require "rails_helper"

RSpec.describe OrganizationAccess::Identity::ContactChange do
  include ActiveJob::TestHelper

  let(:business) { enable_otp_flow(create(:business, phone_country: "EG"), :contact_change) }
  let(:user) do
    create(:user, business: business, phone_number: "01012345678", email: "me@example.com",
                  password: "secret-pass-1", password_confirmation: "secret-pass-1")
  end
  let(:service) { described_class.new }

  def start(kind: :phone_number, value: "01099999999", password: "secret-pass-1", channel: "sms")
    perform_enqueued_jobs do
      service.start(user: user, kind: kind, new_value: value, current_password: password, channel: channel)
    end
  end

  def confirm(handle, destination: "+201099999999")
    service.confirm(user: user, public_id: handle.public_id, otp_code: otp_code_sent_to(destination))
  end

  it "changes the phone number after a code to the NEW value, verified, audited, old contact notified (D12)" do
    handle = start.record
    expect(user.reload.phone_number).to eq("01012345678") # unchanged until confirm
    expect(confirm(handle)).to be_ok
    user.reload
    expect(user).to have_attributes(phone_number: "+201099999999", phone_number_status: "verified")
    audit = AuditLog.find_by(action: "contact_changed", auditable: user)
    expect(audit.metadata.slice("kind", "old_hint", "new_hint")).to eq("kind" => "phone_number", "old_hint" => "••••••78", "new_hint" => "••••••99")
    notice = Messaging::Adapters::Fake.last_to("+201012345678")
    expect(notice.template).to eq("contact_changed_notice")
    expect(notice.body).not_to include("1099999999")
  end

  it "changes the email by email" do
    handle = start(kind: :email, value: "New@Example.com", channel: "email").record
    expect(confirm(handle, destination: "new@example.com")).to be_ok
    expect(user.reload).to have_attributes(email: "new@example.com", email_status: "verified")
    expect(Messaging::Adapters::Fake.last_to("me@example.com").template).to eq("contact_changed_notice")
  end

  describe "generic refusal (Q-F2)" do
    it "answers a wrong password, an unchanged value and a taken value identically" do
      create(:user, business: create(:business), phone_number: "+201077777777")
      wrong    = start(password: "nope")
      same     = start(value: "+201012345678")
      taken    = start(value: "01077777777")
      expect([ wrong.error, same.error, taken.error ]).to all(eq(:change_refused))
      expect(Verification::Challenge.count).to eq(0)
    end

    it "refuses an email used by an account of another business the same way" do
      create(:user, business: create(:business), email: "Taken@Example.com")
      expect(start(kind: :email, value: "taken@example.com", channel: "email").error).to eq(:change_refused)
    end
  end

  it "refuses at confirmation if the value was taken meanwhile (unique backstop)" do
    handle = start.record
    code = otp_code_sent_to("+201099999999")
    create(:user, business: create(:business), phone_number: "01099999999")
    expect(service.confirm(user: user, public_id: handle.public_id, otp_code: code).error).to eq(:change_refused)
    expect(user.reload.phone_number).to eq("01012345678")
  end

  it "invalidates the user's other open challenges and grants (D16)" do
    grant = user.generate_token_for(:password_recovery)
    other = perform_enqueued_jobs do
      Verification.issue(purpose: "contact_verification", channel: "email", destination: "me@example.com",
                         locale: "en", subject: user, business_id: business.id).record
    end
    handle = start.record
    confirm(handle)
    expect(Verification::Challenge.find_by(public_id: other.public_id).status).to eq("cancelled")
    expect(User.find_by_token_for(:password_recovery, grant)).to be_nil
  end

  it "fails if the account is deactivated before confirmation (D16)" do
    handle = start.record
    code = otp_code_sent_to("+201099999999")
    user.update!(active: false)
    expect(service.confirm(user: user, public_id: handle.public_id, otp_code: code)).not_to be_ok
    expect(user.reload.phone_number).to eq("01012345678")
  end

  it "refuses another user's challenge" do
    handle = start.record
    intruder = create(:user, business: business)
    expect(service.confirm(user: intruder, public_id: handle.public_id, otp_code: otp_code_sent_to("+201099999999")).error)
      .to eq(:not_found)
  end

  it "is unavailable while the flow is off" do
    off_user = create(:user, business: create(:business), password: "secret-pass-1", password_confirmation: "secret-pass-1")
    expect(service.start(user: off_user, kind: :phone_number, new_value: "+201099999999",
                         current_password: "secret-pass-1", channel: "sms").error).to eq(:unavailable)
  end

  describe "self-edit through the profile form" do
    it "drops phone and email from one's own editable attributes once the flow is on" do
      expect(UserPolicy.new(user, user).permitted_attributes).not_to include(:phone_number, :email)
      off_user = create(:user, business: create(:business))
      expect(UserPolicy.new(off_user, off_user).permitted_attributes).to include(:phone_number, :email)
    end

    it "keeps administrators able to edit an employee's contacts, which stay unverified (D12)" do
      admin = create(:user, :owner, business: business)
      expect(UserPolicy.new(admin, user).permitted_attributes).to include(:phone_number, :email)
      OrganizationAccess::Accounts.stage(actor: admin, user: user, attributes: { phone_number: "01055555555" })
      user.save!
      expect(user.reload.phone_number_status).to eq("unverified")
    end
  end
end
