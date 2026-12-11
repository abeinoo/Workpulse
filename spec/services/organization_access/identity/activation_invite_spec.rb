require "rails_helper"

RSpec.describe OrganizationAccess::Identity::ActivationInvite do
  let(:business) { enable_otp_flow(create(:business, phone_country: "EG", name: "Gedo"), :account_activation) }
  let(:admin) { create(:user, :owner, business: business) }
  let(:pending) { create(:user, :unregistered, business: business, phone_number: "01012345678", email: "p@example.com") }

  def invite(kind: "phone_number", channel: "sms", user: pending, actor: admin)
    described_class.new.call(actor: actor, user_id: user.id, kind: kind, channel: channel,
                             activation_url: "https://app.example.com/users/activation/new")
  end

  it "sends the activation link (no secret) to the chosen stored contact and audits it" do
    expect(invite).to be_ok
    message = Messaging::Adapters::Fake.last_to("+201012345678")
    expect(message.body).to include("Gedo", "https://app.example.com/users/activation/new")
    expect(message.body).not_to match(/\b\d{6}\b/)
    audit = AuditLog.find_by(action: "activation_invite_sent", auditable: pending)
    expect(audit.actor).to eq(admin)
    expect(audit.metadata.to_s).not_to include("1012345678")
  end

  it "caps invites at 3 per account per day" do
    3.times { expect(invite).to be_ok }
    expect(invite.error).to eq(:daily_limit)
    travel 25.hours do
      expect(invite).to be_ok
    end
  end

  it "refuses when the flow is off, the account is not pending, or the contact is missing" do
    off = create(:user, :unregistered, business: create(:business, phone_country: "EG"), phone_number: "01044444444")
    off_admin = create(:user, :owner, business: off.business)
    expect(invite(user: off, actor: off_admin).error).to eq(:unavailable)

    registered = create(:user, business: business, phone_number: "01055555555")
    expect(invite(user: registered).error).to eq(:not_pending)

    pending.update!(email: nil)
    expect(invite(kind: "email", channel: "email").error).to eq(:invalid_kind)
    expect(invite(channel: "email").error).to eq(:invalid_channel)
  end

  it "never reaches another business's account" do
    foreign = create(:user, :unregistered, phone_number: "01088888888")
    expect { invite(user: foreign) }.to raise_error(ActiveRecord::RecordNotFound)
  end

  it "does not count invites against the one-time-code caps" do
    3.times { invite }
    expect(Messaging.recent_attempts(destination: "+201012345678", category: "verification", since: 1.hour.ago)).to eq(0)
  end
end
