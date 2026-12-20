require "rails_helper"

# Google sign-in, link and unlink services (docs/architecture/google_sign_in.md §7–9).
RSpec.describe "Google Sign-In account services" do
  include_context "google sign-in"

  let(:business) { create(:business) }
  let(:user) { create(:user, business: business, password: "secret-pass-1", password_confirmation: "secret-pass-1") }
  let(:google) { OrganizationAccess::Identity::Google }

  describe OrganizationAccess::Identity::Google::SignIn do
    def sign_in(sub: "google-sub-1", nonce: google_nonce, **claims)
      described_class.new.call(id_token: google_id_token(nonce: nonce, sub: sub, **claims), nonce: nonce)
    end

    it "returns the linked user and records the sign-in time" do
      identity = link_google!(user)
      result = sign_in
      expect(result).to be_ok
      expect(result.record).to eq(user)
      expect(identity.reload.last_sign_in_at).to be_within(2.seconds).of(Time.current)
    end

    # G-1 is superseded for first sign-ins (owner decision 2026-12-19): an
    # email match links only when Google is authoritative for the address
    # (auto_link_spec.rb covers the approved path).
    it "does not link by email when Google is not authoritative for the address" do
      user.update!(email: "person@example.com")
      user.update_column(:email_status, "legacy")
      expect(sign_in(email: "person@example.com").error).to eq(:account_unavailable)
      expect(ExternalIdentity.count).to eq(0)
      expect(User.count).to eq(1)
    end

    it "answers a deactivated (suspended) account and one pending activation explicitly, signing in neither" do
      link_google!(user)
      user.update!(active: false)
      expect(sign_in.error).to eq(:account_inactive)

      pending = create(:user, business: business)
      pending.update_column(:encrypted_password, "")
      link_google!(pending, sub: "pending-sub")
      expect(sign_in(sub: "pending-sub").error).to eq(:account_pending_activation)
    end

    it "does not sign in through an unlinked (soft-removed) identity, nor re-link it automatically" do
      user.update!(email: "person@gmail.com")
      user.update_column(:email_status, "legacy")
      link_google!(user, email: "person@gmail.com").update!(unlinked_at: Time.current, unlinked_by: user)
      expect(sign_in(email: "person@gmail.com").error).to eq(:account_unavailable)
      expect(ExternalIdentity.live.count).to eq(0)
    end

    it "refuses a replayed token + nonce (single use)" do
      link_google!(user)
      nonce = google_nonce
      token = google_id_token(nonce: nonce)
      expect(described_class.new.call(id_token: token, nonce: nonce)).to be_ok
      expect(described_class.new.call(id_token: token, nonce: nonce).error).to eq(:invalid)
    end

    it "refuses a nonce that was never issued, or one issued for linking" do
      link_google!(user)
      expect(sign_in(nonce: "made-up").error).to eq(:invalid)
      expect(sign_in(nonce: google_nonce(purpose: "link", user: user)).error).to eq(:invalid)
    end

    it "does not consume the nonce when the token is invalid" do
      link_google!(user)
      nonce = google_nonce
      bad = google_id_token(nonce: nonce, aud: "someone-else")
      expect(described_class.new.call(id_token: bad, nonce: nonce).error).to eq(:invalid)
      expect(google::Nonces.usable?(nonce: nonce, purpose: "sign_in")).to be(true)
    end

    it "logs the refusal reason without the token" do
      nonce = google_nonce
      token = google_id_token(nonce: nonce)
      logged = []
      allow(Rails.logger).to receive(:info) { |message| logged << message.to_s }
      described_class.new.call(id_token: token, nonce: nonce)
      expect(logged.join).to include("google_sign_in.refused", "no_account")
      expect(logged.join).not_to include(token)
      expect(logged.join).not_to include(nonce)
    end
  end

  describe OrganizationAccess::Identity::Google::Link do
    def link(as: user, password: "secret-pass-1", sub: "google-sub-1", nonce: nil, **claims)
      nonce ||= google_nonce(purpose: "link", user: as)
      described_class.new.call(actor_id: as.id, id_token: google_id_token(nonce: nonce, sub: sub, **claims),
                               nonce: nonce, password: password)
    end

    it "links the account, in the user's business, with a fail-closed audit entry" do
      result = link(email: "Me@Gmail.com")
      expect(result).to be_ok
      expect(result.record).to have_attributes(user: user, business_id: business.id, provider: "google",
                                               subject: "google-sub-1", email: "me@gmail.com")
      audit = AuditLog.find_by(action: "external_identity_linked")
      expect(audit).to have_attributes(actor_id: user.id, auditable: result.record, business_id: business.id)
      expect(audit.metadata).to include("provider" => "google", "external_identity_id" => result.record.id)
    end

    it "requires the current password (G-2)" do
      expect(link(password: "wrong").error).to eq(:password_invalid)
      expect(link(password: "").error).to eq(:password_invalid)
      expect(ExternalIdentity.count).to eq(0)
    end

    it "requires a verified Google email" do
      expect(link(email_verified: false).error).to eq(:email_unverified)
    end

    it "requires a link nonce issued to this user" do
      other = create(:user, business: business)
      expect(link(nonce: google_nonce(purpose: "link", user: other)).error).to eq(:token_invalid)
      expect(link(nonce: google_nonce).error).to eq(:token_invalid)
    end

    it "refuses a Google account already linked to another user (duplicate identity)" do
      other = create(:user, business: create(:business))
      link_google!(other)
      expect(link.error).to eq(:already_linked)
      expect(ExternalIdentity.where(user: user)).to be_empty
    end

    it "refuses a second Google account for the same user" do
      link_google!(user, sub: "first")
      expect(link(sub: "second").error).to eq(:already_linked)
    end

    it "fails closed when the audit entry cannot be written" do
      allow(AuditLog).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(AuditLog.new))
      allow(Rails.error).to receive(:report)
      expect(link.error).to eq(:audit_failed)
      expect(ExternalIdentity.count).to eq(0)
    end

    it "maps a lost race on the unique index to already_linked" do
      allow(ExternalIdentity).to receive(:create!).and_raise(ActiveRecord::RecordNotUnique.new("duplicate"))
      expect(link.error).to eq(:already_linked)
    end
  end

  describe OrganizationAccess::Identity::Google::Unlink do
    def unlink(as: user, password: "secret-pass-1") = described_class.new.call(actor_id: as.id, password: password)

    it "soft-unlinks with a fail-closed audit entry and frees the Google account" do
      identity = link_google!(user)
      expect(unlink).to be_ok
      expect(identity.reload).to have_attributes(unlinked_by: user)
      expect(identity.unlinked_at).to be_present
      expect(AuditLog.find_by(action: "external_identity_unlinked")).to have_attributes(actor_id: user.id, auditable: identity)
      expect { link_google!(create(:user, business: business)) }.not_to raise_error
    end

    it "requires the current password" do
      link_google!(user)
      expect(unlink(password: "wrong").error).to eq(:password_invalid)
      expect(ExternalIdentity.live.count).to eq(1)
    end

    it "answers not_linked when nothing is linked" do
      expect(unlink.error).to eq(:not_linked)
    end

    it "never leaves the account without another sign-in method (requirement 1)" do
      identity = link_google!(user)
      allow_any_instance_of(described_class).to receive(:other_sign_in_method?).and_return(false)
      expect(unlink.error).to eq(:last_sign_in_method)
      expect(identity.reload).to be_live
    end

    it "keeps existing API sessions (requirement 2)" do
      link_google!(user)
      pair = OrganizationAccess::ApiTokens::Issuer.new.call(user_id: user.id)
      expect(unlink).to be_ok
      expect(pair.session.reload.revoked_at).to be_nil
      expect(OrganizationAccess::ApiTokens::Authenticator.call(token: pair.access_token)).to be_present
    end

    it "fails closed when the audit entry cannot be written" do
      identity = link_google!(user)
      allow(AuditLog).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(AuditLog.new))
      allow(Rails.error).to receive(:report)
      expect(unlink.error).to eq(:audit_failed)
      expect(identity.reload).to be_live
    end
  end

  describe "business ownership consistency (requirement 3)" do
    it "is validated by the model" do
      other_business = create(:business)
      identity = ExternalIdentity.new(business_id: other_business.id, user: user, provider: "google",
                                      subject: "x", linked_at: Time.current)
      expect(identity).not_to be_valid
      expect(identity.errors[:user]).to be_present
    end

    it "is enforced by the composite foreign key" do
      other_business = create(:business)
      expect do
        ExternalIdentity.insert_all!([ { business_id: other_business.id, user_id: user.id, provider: "google", subject: "x",
                                         linked_at: Time.current, created_at: Time.current, updated_at: Time.current } ])
      end.to raise_error(ActiveRecord::InvalidForeignKey, /fk_external_identities_user_same_business/)
    end

    it "keeps one live link per Google subject and per user in the database" do
      link_google!(user)
      row = { business_id: business.id, provider: "google", linked_at: Time.current, created_at: Time.current,
              updated_at: Time.current }
      other = create(:user, business: business)
      expect { ExternalIdentity.insert_all!([ row.merge(user_id: other.id, subject: "google-sub-1") ]) }
        .to raise_error(ActiveRecord::RecordNotUnique, /one_live_per_subject/)
    end

    it "keeps one live link per user and provider in the database" do
      link_google!(user)
      row = { business_id: business.id, provider: "google", linked_at: Time.current, created_at: Time.current,
              updated_at: Time.current }
      expect { ExternalIdentity.insert_all!([ row.merge(user_id: user.id, subject: "another") ]) }
        .to raise_error(ActiveRecord::RecordNotUnique, /one_live_per_user/)
    end
  end
end
