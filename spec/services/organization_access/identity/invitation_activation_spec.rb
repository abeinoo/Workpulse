require "rails_helper"

# Account invitations, the employee's side (owner-approved 2026-12-27;
# docs/architecture/account_invitations.md): open → verify the STORED email
# (code or Google) → activate. Each step is separate and none implies the next.
RSpec.describe OrganizationAccess::Identity::InvitationActivation do
  include ActiveJob::TestHelper
  include_context "google sign-in"

  let(:business) { create(:business, phone_country: "EG") }
  let(:admin) { create(:user, :owner, business: business) }
  let(:email) { "mona.staff@gmail.com" }
  let!(:pending) do
    create(:user, :unregistered, business: business, first_name: "Mona", last_name: "Adel",
                                 phone_number: "01012345678", email: email)
  end
  let(:flow) { described_class.new }

  def issue(user = pending) = OrganizationAccess::Identity::AccountInvitations.new.issue!(actor: admin, user_id: user.id)
  def token = @token ||= issue.record.token
  def invitation = AccountInvitation.find_by_token(token)

  def start_code(invitation_token = token)
    perform_enqueued_jobs { flow.start_email_code(token: invitation_token) }
  end

  def verify_code(invitation_token = token)
    handle = start_code(invitation_token).record
    flow.verify_email_code(token: invitation_token, public_id: handle.public_id, otp_code: otp_code_sent_to(email))
  end

  def google(invitation_token = token, email_claim: email, sub: "google-sub-mona", **claims)
    nonce = google_nonce
    flow.verify_google(token: invitation_token, id_token: google_id_token(nonce: nonce, sub: sub, email: email_claim, **claims),
                       nonce: nonce)
  end

  it "starts pending: no activation, unverified email, no password" do
    expect(pending).to be_pending_activation
    expect(pending.email_status).to eq("unverified")
    expect(pending.encrypted_password).to be_blank
  end

  describe "open" do
    it "shows only masked contacts and the available methods, and never activates" do
      result = flow.open(token: token)

      expect(result).to be_ok
      preview = result.record
      expect(preview.business_name).to eq(business.name)
      expect(preview.first_name).to eq("Mona")
      expect(preview.email_hint).to eq("m•••@gmail.com")
      expect(preview.phone_hint).to eq("••••••78")
      expect(preview.to_h.values.join(" ")).not_to include(email, "01012345678")
      expect(preview.methods).to eq(email_code: true, google: true)
      expect(preview.contact_verified).to be(false)

      expect(invitation.opened_at).to be_present
      expect(invitation.used_at).to be_nil
      expect(pending.reload).to be_pending_activation
      expect(pending.email_status).to eq("unverified")
    end

    it "keeps the first opening time" do
      flow.open(token: token)
      first = invitation.opened_at
      travel 1.hour do
        flow.open(token: token)
      end
      expect(invitation.reload.opened_at).to eq(first)
    end

    it "answers one :invalid for unknown, blank and oversized tokens" do
      expect(flow.open(token: "nope").error).to eq(:invalid)
      expect(flow.open(token: "").error).to eq(:invalid)
      expect(flow.open(token: "x" * 500).error).to eq(:invalid)
    end
  end

  describe "email one-time code" do
    it "sends the code only to the stored email and proves it" do
      handle = start_code.record
      expect(handle.destination_hint).to eq("m•••@gmail.com")
      expect(Messaging::Adapters::Fake.inbox.map(&:destination)).to eq([ email ])

      result = flow.verify_email_code(token: token, public_id: handle.public_id, otp_code: otp_code_sent_to(email))
      expect(result).to be_ok
      expect(result.record.verification_method).to eq("email_code")
      expect(pending.reload.email_status).to eq("verified")
      expect(pending).to be_pending_activation
      expect(invitation.contact_verified_at).to be_present
      expect(invitation.verification_method).to eq("email_code")
      expect(invitation.used_at).to be_nil
    end

    it "refuses a wrong code without verifying anything" do
      handle = start_code.record
      result = flow.verify_email_code(token: token, public_id: handle.public_id, otp_code: "000000")
      expect(result.error).to eq(:invalid)
      expect(pending.reload.email_status).to eq("unverified")
      expect(invitation.contact_verified_at).to be_nil
    end

    it "refuses a code challenge that belongs to another invitation" do
      other = create(:user, :unregistered, business: business, email: "other.person@example.com")
      other_token = issue(other).record.token
      other_handle = perform_enqueued_jobs { flow.start_email_code(token: other_token) }.record
      start_code

      result = flow.verify_email_code(token: token, public_id: other_handle.public_id,
                                      otp_code: otp_code_sent_to("other.person@example.com"))
      expect(result.error).to eq(:invalid)
      expect(pending.reload.email_status).to eq("unverified")
      expect(other.reload.email_status).to eq("unverified")
    end

    it "is not available without a stored email (phone-only): nothing is sent, consumed or activated" do
      phone_only = create(:user, :unregistered, business: business, phone_number: "01098765432", email: nil)
      phone_token = issue(phone_only).record.token

      preview = flow.open(token: phone_token).record
      expect(preview.methods).to eq(email_code: false, google: false)
      expect(preview.phone_verification).to eq("unavailable")
      expect(preview.email_hint).to be_nil

      expect(start_code(phone_token).error).to eq(:method_unavailable)
      expect(google(phone_token).error).to eq(:method_unavailable)
      expect(Messaging::Adapters::Fake.inbox).to be_empty
      stored = AccountInvitation.find_by_token(phone_token)
      expect(stored.used_at).to be_nil
      expect(stored.contact_verified_at).to be_nil
      expect(phone_only.reload).to be_pending_activation
    end
  end

  describe "Google" do
    it "proves the stored email with an authoritative, verified, exactly matching Google email, without linking" do
      result = google

      expect(result).to be_ok
      expect(result.record.verification_method).to eq("google")
      expect(pending.reload.email_status).to eq("verified")
      expect(pending).to be_pending_activation
      expect(ExternalIdentity.where(user_id: pending.id)).to be_empty
    end

    it "refuses another email, an unverified email and a non-authoritative domain" do
      expect(google(email_claim: "someone.else@gmail.com").error).to eq(:google_mismatch)
      expect(google(email_verified: false).error).to eq(:google_mismatch)

      pending.update!(email: "mona@company.example")
      company_token = issue.record.token
      expect(google(company_token, email_claim: "mona@company.example").error).to eq(:google_mismatch)
      expect(google(company_token, email_claim: "mona@company.example", hd: "company.example")).to be_ok
    end

    it "refuses a Google account that is linked to another account" do
      someone = create(:user, business: business, email: "someone@example.com", password: "secret-pass-1",
                              password_confirmation: "secret-pass-1")
      link_google!(someone, sub: "google-sub-mona", email: "someone@example.com")
      expect(google.error).to eq(:google_mismatch)
      expect(pending.reload.email_status).to eq("unverified")
    end

    it "refuses an invalid token or a replayed nonce" do
      nonce = google_nonce
      id_token = google_id_token(nonce: nonce, sub: "google-sub-mona", email: email)
      expect(flow.verify_google(token: token, id_token: "garbage", nonce: nonce).error).to eq(:google_invalid)
      expect(flow.verify_google(token: token, id_token: id_token, nonce: nonce)).to be_ok
      expect(flow.verify_google(token: token, id_token: id_token, nonce: nonce).error).to eq(:google_invalid)
    end
  end

  describe "activate" do
    it "activates the existing account once, audits it, and creates no user or link" do
      grant = verify_code.record
      expect do
        result = flow.activate(token: token, grant: grant.token, ip_address: "203.0.113.9")
        expect(result).to be_ok
        expect(result.record.id).to eq(pending.id)
      end.not_to change(User, :count)

      pending.reload
      expect(pending.activated_at).to be_present
      expect(pending).not_to be_pending_activation
      expect(pending.encrypted_password).to be_blank
      expect(invitation.used_at).to be_present
      expect(invitation.grant_digest).to be_nil
      expect(ExternalIdentity.count).to eq(0)

      audit = AuditLog.find_by(action: "account_activated", auditable: pending)
      expect(audit.actor).to eq(pending)
      expect(audit.metadata).to include("method" => "invitation", "verification_method" => "email_code",
                                        "invitation_id" => invitation.id, "ip_address" => "203.0.113.9")
      expect(AuditLog.all.map { |log| log.attributes.to_json }.join).not_to include(token, grant.token)
    end

    it "is single use: the same token and grant never activate twice" do
      grant = verify_code.record
      expect(flow.activate(token: token, grant: grant.token)).to be_ok
      expect(flow.activate(token: token, grant: grant.token).error).to eq(:invalid)
      expect(flow.open(token: token).error).to eq(:invalid)
      expect(AuditLog.where(action: "account_activated").count).to eq(1)
    end

    it "never activates without a verified contact, or with a wrong or expired grant" do
      expect(flow.activate(token: token, grant: "anything").error).to eq(:invalid)
      grant = verify_code.record
      expect(flow.activate(token: token, grant: "#{grant.token}x").error).to eq(:invalid)
      travel 11.minutes do
        expect(flow.activate(token: token, grant: grant.token).error).to eq(:invalid)
      end
      expect(pending.reload).to be_pending_activation
    end

    it "binds the grant to its own invitation" do
      other = create(:user, :unregistered, business: business, email: "other.person@example.com")
      other_token = issue(other).record.token
      other_handle = perform_enqueued_jobs { flow.start_email_code(token: other_token) }.record
      other_grant = flow.verify_email_code(token: other_token, public_id: other_handle.public_id,
                                           otp_code: otp_code_sent_to("other.person@example.com")).record
      verify_code

      expect(flow.activate(token: token, grant: other_grant.token).error).to eq(:invalid)
      expect(pending.reload).to be_pending_activation
    end

    it "lets the activated account sign in by email code afterwards (existing sign-in rules)" do
      flow.activate(token: token, grant: verify_code.record.token)
      expect(OrganizationAccess::Identity::SignInEligibility.outcome(pending.reload)).to eq(:eligible)
    end

    it "leaves Google auto-linking to the next Google sign-in" do
      flow.activate(token: token, grant: google.record.token)
      nonce = google_nonce
      signed_in = OrganizationAccess::Identity::Google::SignIn.new
                    .call(id_token: google_id_token(nonce: nonce, sub: "google-sub-mona", email: email), nonce: nonce)
      expect(signed_in).to be_ok
      expect(ExternalIdentity.live.find_by(user_id: pending.id, subject: "google-sub-mona")).to be_present
    end
  end

  describe "rules checked at every step" do
    def all_steps_refused(invitation_token, grant: nil)
      expect(flow.open(token: invitation_token).error).to eq(:invalid)
      expect(flow.start_email_code(token: invitation_token).error).to eq(:invalid)
      expect(google(invitation_token).error).to eq(:invalid)
      expect(flow.activate(token: invitation_token, grant: grant || "g").error).to eq(:invalid)
    end

    it "expires after 7 days" do
      token
      travel 7.days + 1.minute do
        all_steps_refused(token)
      end
    end

    it "stops on deactivation (and revokes the invitation)" do
      grant = verify_code.record
      OrganizationAccess::Accounts.toggle_active!(actor: admin, user: pending)
      expect(invitation.revoke_reason).to eq("deactivated")
      expect(invitation.revoked_by).to eq(admin)
      all_steps_refused(token, grant: grant.token)

      OrganizationAccess::Accounts.toggle_active!(actor: admin, user: pending)
      all_steps_refused(token, grant: grant.token)
      expect(pending.reload).to be_pending_activation
    end

    it "stops when the stored email changes, even back to the same value" do
      grant = verify_code.record
      pending.update!(email: "new.address@gmail.com")
      expect(invitation.revoke_reason).to eq("contact_changed")
      all_steps_refused(token, grant: grant.token)
    end

    it "stops when the stored phone changes, even if the row was rewritten outside the model" do
      token
      User.where(id: pending.id).update_all(phone_number: "01000000000")
      all_steps_refused(token)
      expect(invitation.revoked_at).to be_nil # the snapshot check alone refuses
    end

    it "stops when a newer invitation supersedes it" do
      old_token = token
      issue
      expect(AccountInvitation.find_by_token(old_token).revoke_reason).to eq("superseded")
      all_steps_refused(old_token)
    end

    it "stops when an administrator revokes it" do
      token
      OrganizationAccess::Identity::AccountInvitations.new.revoke!(actor: admin, user_id: pending.id)
      all_steps_refused(token)
    end

    it "stops when the account was activated another way (a password set by an administrator)" do
      token
      pending.update!(password: "secret-pass-1", password_confirmation: "secret-pass-1")
      all_steps_refused(token)
    end

    it "stops when the business is deactivated" do
      token
      business.update_column(:active, false)
      all_steps_refused(token)
    end

    it "never answers an invitation of one business with an account of another" do
      token
      other_business = create(:business)
      AccountInvitation.where(id: invitation.id).update_all(business_id: other_business.id)
      all_steps_refused(token)
    end
  end
end
