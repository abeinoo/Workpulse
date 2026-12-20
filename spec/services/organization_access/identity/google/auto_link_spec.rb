require "rails_helper"

# First Google sign-in with automatic linking (owner decision 2026-12-19;
# docs/architecture/authentication_modernization.md §6). Exercised through
# Google::SignIn, the only caller, with locally signed ID tokens.
RSpec.describe "Google first sign-in: automatic linking" do
  include_context "google sign-in"

  let(:business) { create(:business) }
  let(:user) do
    create(:user, business: business, email: "staff.person@gmail.com", first_name: "Mona", last_name: "Adel",
                  password: "secret-pass-1", password_confirmation: "secret-pass-1").tap do |u|
      u.update_column(:email_status, "legacy")
    end
  end

  def sign_in(sub: "google-sub-new", email: "staff.person@gmail.com", nonce: google_nonce, **claims)
    OrganizationAccess::Identity::Google::SignIn.new
                                                .call(id_token: google_id_token(nonce: nonce, sub: sub, email: email, **claims),
                                                      nonce: nonce)
  end

  describe "the approved path" do
    it "links the matching account, signs it in, and audits the link without secrets" do
      user
      nonce = google_nonce
      token = google_id_token(nonce: nonce, sub: "google-sub-new", email: "staff.person@gmail.com")
      result = OrganizationAccess::Identity::Google::SignIn.new.call(id_token: token, nonce: nonce)

      expect(result).to be_ok
      expect(result.record).to eq(user)
      identity = ExternalIdentity.live.sole
      expect(identity).to have_attributes(user: user, business_id: business.id, provider: "google",
                                          subject: "google-sub-new", email: "staff.person@gmail.com")
      expect(identity.last_sign_in_at).to be_present

      audit = AuditLog.find_by!(action: "external_identity_linked")
      expect(audit).to have_attributes(actor_id: user.id, auditable: identity, business_id: business.id)
      expect(audit.metadata).to include("provider" => "google", "external_identity_id" => identity.id,
                                        "user_id" => user.id, "link_method" => "verified_email_match")
      serialized = audit.attributes.to_json
      expect(serialized).not_to include(token, nonce, "google-sub-new")
    end

    it "matches the address case-insensitively, never by display name" do
      user
      expect(sign_in(email: "Staff.Person@Gmail.com")).to be_ok

      other = create(:user, business: business, email: "other@gmail.com", first_name: "Mona", last_name: "Adel")
      other.update_column(:email_status, "legacy")
      result = sign_in(sub: "sub-by-name", email: "someone.else@gmail.com", name: "Mona Adel")
      expect(result.error).to eq(:no_account)
      expect(ExternalIdentity.where(user: other)).to be_empty
    end

    it "links a Google Workspace account whose hd is the address's own domain" do
      user.update!(email: "mona@salon.example")
      user.update_column(:email_status, "verified")
      expect(sign_in(email: "mona@salon.example", hd: "salon.example")).to be_ok
    end

    it "accepts an email that was verified by an earlier one-time code" do
      user.update_column(:email_status, "verified")
      expect(sign_in).to be_ok
    end

    it "signs in through the link afterwards, without matching the email again" do
      user
      expect(sign_in).to be_ok
      user.update!(email: "changed@example.com") # the link, not the email, identifies the person now

      expect { expect(sign_in(email: "staff.person@gmail.com")).to be_ok }.not_to change(ExternalIdentity, :count)
      expect(AuditLog.where(action: "external_identity_linked").count).to eq(1)
    end
  end

  describe "refusals (no link, no sign-in)" do
    before { user }

    it "refuses an unverified Google email" do
      expect(sign_in(email_verified: false).error).to eq(:email_unverified)
      expect(sign_in(email_verified: nil).error).to eq(:email_unverified)
      expect(sign_in(email: nil).error).to eq(:email_unverified)
      expect(ExternalIdentity.count).to eq(0)
    end

    it "answers no_account for an address no account uses (mismatched or unknown), creating nothing" do
      expect { expect(sign_in(email: "nobody@gmail.com").error).to eq(:no_account) }
        .not_to change { [ User.count, Business.count, ExternalIdentity.count, RegistrationRequest.count ] }
    end

    it "never links when Google is not authoritative for the address" do
      user.update!(email: "mona@yahoo.example")
      user.update_column(:email_status, "legacy")
      expect(sign_in(email: "mona@yahoo.example").error).to eq(:account_unavailable)
      expect(sign_in(email: "mona@yahoo.example", hd: "other.example").error).to eq(:account_unavailable)
      expect(ExternalIdentity.count).to eq(0)
    end

    it "refuses an inactive account and one pending activation" do
      user.update!(active: false)
      expect(sign_in.error).to eq(:account_inactive)

      pending = create(:user, business: business, email: "pending.person@gmail.com")
      pending.update_columns(encrypted_password: "", email_status: "legacy")
      expect(sign_in(sub: "pending-sub", email: "pending.person@gmail.com").error).to eq(:account_pending_activation)
      expect(ExternalIdentity.count).to eq(0)
    end

    it "refuses an account whose stored email is not a trusted contact (D2)" do
      user.update_column(:email_status, "unverified")
      expect(sign_in.error).to eq(:account_unavailable)
      expect(ExternalIdentity.count).to eq(0)
    end

    it "never replaces the account's existing Google link with another Google account" do
      existing = link_google!(user, sub: "first-google", email: "staff.person@gmail.com")
      expect(sign_in(sub: "second-google").error).to eq(:identity_conflict)
      expect(existing.reload).to be_live
      expect(ExternalIdentity.live.where(user: user).pluck(:subject)).to eq([ "first-google" ])
    end

    it "uses an existing link of the Google subject, never the email, when the subject is linked elsewhere" do
      other = create(:user, business: create(:business), email: "other.owner@gmail.com")
      link_google!(other, sub: "google-sub-new")
      result = sign_in(email: "staff.person@gmail.com")
      expect(result.record).to eq(other)
      expect(ExternalIdentity.where(user: user)).to be_empty
    end

    it "never re-links an account whose owner removed a Google link" do
      link_google!(user, sub: "old-google").update!(unlinked_at: Time.current, unlinked_by: user)
      expect(sign_in.error).to eq(:account_unavailable)
      expect(sign_in(sub: "old-google").error).to eq(:account_unavailable)
      expect(ExternalIdentity.live.count).to eq(0)
    end

    it "refuses when the account changed under the row lock" do
      allow_any_instance_of(OrganizationAccess::Identity::Google::LinkRecord)
        .to receive(:create!).and_raise(OrganizationAccess::Identity::Google::LinkRecord::Refused)
      expect(sign_in.error).to eq(:account_unavailable)
    end

    it "re-checks the account's email under the row lock" do
      record = OrganizationAccess::Identity::Google::LinkRecord.new
      allow(OrganizationAccess::Identity::Google::LinkRecord).to receive(:new).and_return(record)
      allow(record).to receive(:create!).and_wrap_original do |original, **kwargs, &guard|
        user.update_column(:email, "moved@gmail.com") # an administrator changes it in between
        original.call(**kwargs, &guard)
      end
      expect(sign_in.error).to eq(:account_unavailable)
      expect(ExternalIdentity.count).to eq(0)
    end

    it "links nothing when the audit entry cannot be written (fail-closed)" do
      allow_any_instance_of(OrganizationAccess::Identity::Google::LinkRecord)
        .to receive(:log_audit!).and_raise(AuditLoggable::AuditWriteFailed)
      expect(sign_in.error).to eq(:audit_failed)
      expect(ExternalIdentity.count).to eq(0)
    end

    it "keeps every token problem the opaque :invalid, before any account is looked at" do
      expect(sign_in(aud: "someone-else").error).to eq(:invalid)
      expect(sign_in(iss: "https://evil.example").error).to eq(:invalid)
      expect(sign_in(exp: 1.minute.ago.to_i, iat: 2.hours.ago.to_i).error).to eq(:invalid)
      expect(sign_in(sub: nil).error).to eq(:invalid)
      expect(sign_in(key: GoogleSignInHelpers.other_key).error).to eq(:invalid)
      expect(ExternalIdentity.count).to eq(0)
    end
  end

  describe OrganizationAccess::Identity::Google do
    def claims(email:, verified: true, hd: nil)
      OrganizationAccess::Identity::Google::IdTokenVerifier::Claims.new(subject: "s", email: email,
                                                                        email_verified: verified, hosted_domain: hd)
    end

    it "is authoritative for verified @gmail.com and for Workspace addresses of their own domain only" do
      expect(described_class.authoritative_email?(claims(email: "a@gmail.com"))).to be(true)
      expect(described_class.authoritative_email?(claims(email: "a@gmail.com", verified: false))).to be(false)
      expect(described_class.authoritative_email?(claims(email: "a@corp.example", hd: "corp.example"))).to be(true)
      expect(described_class.authoritative_email?(claims(email: "a@corp.example", hd: "other.example"))).to be(false)
      expect(described_class.authoritative_email?(claims(email: "a@corp.example"))).to be(false)
      expect(described_class.authoritative_email?(claims(email: "a@googlemail.com"))).to be(false)
      expect(described_class.authoritative_email?(claims(email: nil))).to be(false)
    end
  end
end
