require "rails_helper"

# Account invitations, the administrator's side (owner-approved 2026-12-27).
RSpec.describe OrganizationAccess::Identity::AccountInvitations do
  let(:business) { create(:business) }
  let(:admin) { create(:user, :owner, business: business) }
  let!(:pending) { create(:user, :unregistered, business: business, phone_number: "01012345678", email: "mona@example.com") }
  let(:service) { described_class.new }

  it "issues a 7-day invitation bound to the stored contacts, storing only digests, audited without the token" do
    freeze_time do
      result = service.issue!(actor: admin, user_id: pending.id)
      expect(result).to be_ok
      token = result.record.token
      invitation = result.record.invitation

      expect(token.length).to be >= 40
      expect(invitation.token_digest).not_to include(token)
      expect(AccountInvitation.find_by_token(token)).to eq(invitation)
      expect(invitation.expires_at).to eq(7.days.from_now)
      expect(invitation.created_by).to eq(admin)
      expect(invitation.business_id).to eq(business.id)
      expect(invitation.contact_snapshot_matches?(pending)).to be(true)
      expect(invitation.attributes.values.map(&:to_s).join).not_to include(token, "mona@example.com", "01012345678")

      audit = AuditLog.find_by(action: "account_invitation_created", auditable: invitation)
      expect(audit.actor).to eq(admin)
      expect(audit.metadata).to include("user_id" => pending.id, "contacts" => %w[phone_number email])
      expect(audit.attributes.to_json).not_to include(token)
    end
  end

  it "keeps invitation history: deleting an invited employee is refused cleanly and changes nothing" do
    invitation = service.issue!(actor: admin, user_id: pending.id).record.invitation

    result = nil
    expect { result = OrganizationAccess::DeleteUser.new(pending.id, actor: admin).call }
      .not_to change { [ User.count, AccountInvitation.count, AuditLog.where(action: "delete_employee").count ] }
    expect(result).not_to be_ok
    expect(result.error).to eq(:linked_records)
    expect(invitation.reload.revoked_at).to be_nil
  end

  it "never creates a user" do
    admin
    expect { service.issue!(actor: admin, user_id: pending.id) }.not_to change(User, :count)
  end

  it "supersedes the open invitation: one open invitation per account" do
    first = service.issue!(actor: admin, user_id: pending.id).record
    second = service.issue!(actor: admin, user_id: pending.id).record

    expect(first.invitation.reload.revoke_reason).to eq("superseded")
    expect(first.invitation.revoked_by).to eq(admin)
    expect(AccountInvitation.unfinished.where(user_id: pending.id)).to eq([ second.invitation ])
    expect(AuditLog.find_by(action: "account_invitation_created", auditable: second.invitation).metadata["superseded_invitation_ids"])
      .to eq([ first.invitation.id ])
  end

  it "reports how many invitations a new one replaced (none for the first), never a token of the old one" do
    first = service.issue!(actor: admin, user_id: pending.id).record
    second = service.issue!(actor: admin, user_id: pending.id).record
    expect(first.replaced_count).to eq(0)
    expect(second.replaced_count).to eq(1)
    expect(second.to_h.keys).to contain_exactly(:invitation, :token, :replaced_count)
    expect(second.token).not_to eq(first.token)
  end

  it "refuses registered, activated, inactive and own accounts, and accounts of another business" do
    registered = create(:user, business: business, password: "secret-pass-1", password_confirmation: "secret-pass-1")
    activated = create(:user, :unregistered, business: business).tap { |u| u.update_column(:activated_at, Time.current) }
    inactive = create(:user, :unregistered, business: business, active: false)
    foreign = create(:user, :unregistered)

    [ registered, activated, inactive, admin, foreign ].each do |user|
      expect(service.issue!(actor: admin, user_id: user.id).error).to eq(:not_eligible)
    end
    expect(AccountInvitation.count).to eq(0)
  end

  it "issues for a phone-only account (activation itself waits for phone verification)" do
    phone_only = create(:user, :unregistered, business: business, phone_number: "01098765432", email: nil)
    expect(service.issue!(actor: admin, user_id: phone_only.id)).to be_ok
  end

  it "rolls back when the audit entry cannot be written" do
    allow(AuditLog).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(AuditLog.new))
    expect(service.issue!(actor: admin, user_id: pending.id).error).to eq(:issue_failed)
    expect(AccountInvitation.count).to eq(0)
  end

  describe "revoke!" do
    it "revokes the open invitation and audits it" do
      invitation = service.issue!(actor: admin, user_id: pending.id).record.invitation
      expect(service.revoke!(actor: admin, user_id: pending.id)).to be_ok
      expect(invitation.reload).to have_attributes(revoke_reason: "revoked", revoked_by: admin)
      expect(AuditLog.where(action: "account_invitation_revoked", auditable: invitation).count).to eq(1)
      expect(service.revoke!(actor: admin, user_id: pending.id).error).to eq(:no_open_invitation)
    end

    it "never reaches another business's account" do
      foreign = create(:user, :unregistered)
      foreign_admin = create(:user, :owner, business: foreign.business)
      described_class.new.issue!(actor: foreign_admin, user_id: foreign.id)
      expect(service.revoke!(actor: admin, user_id: foreign.id).error).to eq(:no_open_invitation)
      expect(AccountInvitation.unfinished.where(user_id: foreign.id).count).to eq(1)
    end
  end

  describe "automatic revocation (User save hooks)" do
    let!(:invitation) { service.issue!(actor: admin, user_id: pending.id).record.invitation }

    it "revokes on deactivation through the edit form path, naming the administrator" do
      OrganizationAccess::Accounts.stage(actor: admin, user: pending, attributes: { active: false })
      pending.save!
      expect(invitation.reload).to have_attributes(revoke_reason: "deactivated", revoked_by: admin)
      expect(AuditLog.find_by(action: "account_invitation_revoked", auditable: invitation).actor).to eq(admin)
    end

    it "revokes on a phone change" do
      pending.update!(phone_number: "01099999999")
      expect(invitation.reload.revoke_reason).to eq("contact_changed")
    end

    it "leaves the invitation alone on unrelated changes" do
      pending.update!(first_name: "Mona Renamed")
      expect(invitation.reload.revoked_at).to be_nil
    end

    it "never blocks a deactivation when its audit entry fails" do
      allow(AuditLog).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(AuditLog.new))
      OrganizationAccess::Accounts.toggle_active!(actor: admin, user: pending)
      expect(pending.reload.active).to be(false)
      expect(invitation.reload.revoke_reason).to eq("deactivated")
    end
  end

  describe "database guarantees" do
    let!(:invitation) { service.issue!(actor: admin, user_id: pending.id).record.invitation }

    it "allows one open invitation per account" do
      copy = invitation.attributes.except("id").merge("token_digest" => "other")
      expect { AccountInvitation.insert!(copy) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "rejects a used invitation without a verified contact, and a used-and-revoked one" do
      savepoint = ->(&block) { AccountInvitation.transaction(requires_new: true, &block) }
      expect { savepoint.call { invitation.update_columns(used_at: Time.current) } }
        .to raise_error(ActiveRecord::StatementInvalid, /used_needs_verification/)
      expect do
        savepoint.call do
          invitation.update_columns(contact_verified_at: Time.current, verification_method: "google", used_at: Time.current,
                                    revoked_at: Time.current, revoke_reason: "revoked")
        end
      end.to raise_error(ActiveRecord::StatementInvalid, /used_or_revoked/)
    end
  end
end
