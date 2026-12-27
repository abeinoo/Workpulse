require "rails_helper"

RSpec.describe "OTP self-registration services" do
  include ActiveJob::TestHelper

  let(:business) { registration_business(name: "Gedo") }
  let(:owner) { create(:user, :owner, business: business) }
  let!(:link) { registration_link_for(business, actor: owner) }
  let(:submission) { OrganizationAccess::Identity::RegistrationSubmission.new }
  let(:review) { OrganizationAccess::Identity::RegistrationReview.new }

  def submit(identifier: "01012345678", destination: "+201012345678", channel: "sms", first: "Mona", last: "Ali", via: link)
    handle = perform_enqueued_jobs do
      submission.start(link: via, first_name: first, last_name: last, identifier: identifier, channel: channel).record
    end
    submission.verify(link: via, public_id: handle.public_id, otp_code: otp_code_sent_to(destination),
                      first_name: first, last_name: last, ip_address: "10.0.0.1")
  end

  describe "registration links (D3)" do
    it "keeps one active link per business; rotation revokes the old token at once, audited" do
      first = link
      second = OrganizationAccess::Identity::RegistrationLinks.new.rotate!(actor: owner).record
      expect(BusinessRegistrationLink.resolve(first.token)).to be_nil
      expect(BusinessRegistrationLink.resolve(second.token)).to eq(second)
      expect(first.reload.revoked_by).to eq(owner)
      expect(AuditLog.where(action: %w[registration_link_created registration_link_rotated]).count).to eq(2)
    end

    it "refuses to create a link while Active Record encryption is not configured (never attempts the encrypted write)" do
      allow(EncryptionReadiness).to receive(:ready?).and_return(false)
      result = OrganizationAccess::Identity::RegistrationLinks.new.rotate!(actor: owner)
      expect(result.error).to eq(:encryption_unavailable)
      expect(BusinessRegistrationLink.count).to eq(1) # only the link created before readiness was withdrawn
      expect(AuditLog.where(action: %w[registration_link_created registration_link_rotated]).count).to eq(1)
    end

    it "revokes the link" do
      token = link.token
      expect(OrganizationAccess::Identity::RegistrationLinks.new.revoke!(actor: owner)).to be_ok
      expect(BusinessRegistrationLink.resolve(token)).to be_nil
    end

    it "stores the token encrypted and looks it up by digest" do
      raw = BusinessRegistrationLink.connection.select_value("SELECT token FROM business_registration_links WHERE id = #{link.id}")
      expect(raw).not_to include(link.token)
      expect(link.token_digest).to eq(Digest::SHA256.hexdigest(link.token))
    end
  end

  describe "submission (D7, D14)" do
    it "creates a pending request after the code, always answering submitted" do
      expect(submit.record).to eq(:submitted)
      request = RegistrationRequest.last
      expect(request).to have_attributes(business: business, status: "pending_review", first_name: "Mona",
                                         phone_number: "+201012345678", verified_channel: "sms")
      expect(request.expires_at).to be_within(1.minute).of(30.days.from_now)
      expect(request.submitted_ip_digest).not_to eq("10.0.0.1")
    end

    it "accepts an email instead of a phone" do
      submit(identifier: "Mona@Example.com", destination: "mona@example.com", channel: "email")
      expect(RegistrationRequest.last).to have_attributes(email: "mona@example.com", phone_number: nil)
    end

    it "answers submitted without a second open request for the same contact" do
      submit
      expect(submit.record).to eq(:submitted)
      expect(RegistrationRequest.count).to eq(1)
    end

    it "answers submitted for an identifier that already belongs to an account (D7)" do
      create(:user, phone_number: "+201012345678")
      expect(submit.record).to eq(:submitted)
      expect(RegistrationRequest.count).to eq(1)
    end

    it "blocks reapplying within 7 days of a rejection, then allows it (D14)" do
      submit
      review.reject(actor: owner, request_id: RegistrationRequest.last.id, note: "Not hiring")
      expect(submit.record).to eq(:submitted)
      expect(RegistrationRequest.count).to eq(1)
      travel 8.days do
        submit
        expect(RegistrationRequest.where(status: "pending_review").count).to eq(1)
      end
    end

    it "refuses while the business's registration flow is off, and for a revoked link" do
      other = create(:business, phone_country: "EG")
      other_link = registration_link_for(other)
      expect(submission.start(link: other_link, first_name: "A", last_name: "B", identifier: "01012345678", channel: "sms").error)
        .to eq(:unavailable)
      OrganizationAccess::Identity::RegistrationLinks.new.revoke!(actor: owner)
      expect(submission.start(link: link.reload, first_name: "A", last_name: "B", identifier: "01012345678", channel: "sms").error)
        .to eq(:link_invalid)
    end

    it "keeps the surrounding transaction alive when a concurrent duplicate wins the insert (savepoint, audit L1)" do
      handle = perform_enqueued_jobs do
        submission.start(link: link, first_name: "A", last_name: "B", identifier: "01012345678", channel: "sms").record
      end
      # A real PostgreSQL unique violation: the "concurrent" identical request
      # lands after the duplicate check, just before this submission's insert
      # savepoint opens.
      allow(RegistrationRequest).to receive(:transaction).and_wrap_original do |original, *args, **options, &block|
        if options[:requires_new]
          RegistrationRequest.insert!({ business_id: link.business_id, registration_link_id: link.id,
                                        status: "pending_review", first_name: "Other", last_name: "Racer",
                                        phone_number: "+201012345678",
                                        contact_digest: Verification.digest_destination("+201012345678"),
                                        verified_channel: "sms", contact_verified_at: Time.current,
                                        expires_at: 30.days.from_now, created_at: Time.current, updated_at: Time.current })
        end
        original.call(*args, **options, &block)
      end
      result = submission.verify(link: link, public_id: handle.public_id, otp_code: otp_code_sent_to("+201012345678"),
                                 first_name: "A", last_name: "B")
      expect(result.record).to eq(:submitted)
      expect(RegistrationRequest.where(status: "pending_review").pluck(:first_name)).to eq([ "Other" ])
      expect(Verification::Challenge.find_by(public_id: handle.public_id).status).to eq("consumed")
    end

    it "creates nothing when the link is revoked between the code and the confirmation" do
      handle = perform_enqueued_jobs do
        submission.start(link: link, first_name: "A", last_name: "B", identifier: "01012345678", channel: "sms").record
      end
      OrganizationAccess::Identity::RegistrationLinks.new.revoke!(actor: owner)
      result = submission.verify(link: link.reload, public_id: handle.public_id, otp_code: otp_code_sent_to("+201012345678"),
                                 first_name: "A", last_name: "B")
      expect(result.error).to eq(:link_invalid)
      expect(RegistrationRequest.count).to eq(0)
    end

    it "never accepts a challenge issued through another business's link" do
      other = registration_business
      other_link = registration_link_for(other)
      handle = perform_enqueued_jobs do
        submission.start(link: other_link, first_name: "A", last_name: "B", identifier: "01012345678", channel: "sms").record
      end
      result = submission.verify(link: link, public_id: handle.public_id, otp_code: otp_code_sent_to("+201012345678"),
                                 first_name: "A", last_name: "B")
      expect(result).not_to be_ok
      expect(RegistrationRequest.count).to eq(0)
    end
  end

  describe "review (TQ-2, TQ-8, Q-F2)" do
    before { submit }

    let(:request_record) { RegistrationRequest.last }

    it "approves: account through Accounts + the Workforce contract, contact verified, applicant notified" do
      result = review.approve(actor: owner, request_id: request_record.id)
      expect(result).to be_ok
      user = result.record
      expect(user).to have_attributes(business: business, first_name: "Mona", last_name: "Ali",
                                      phone_number: "+201012345678", phone_number_status: "verified")
      expect(user.pending_activation?).to be(true)
      expect(request_record.reload).to have_attributes(status: "approved", user: user, reviewed_by: owner)
      notice = Messaging::Adapters::Fake.last_to("+201012345678")
      expect(notice.template).to eq("registration_approved")
      # No link (2026-12-27): the administrator sends an account invitation.
      expect(notice.body).to include(I18n.t("messaging.templates.registration_approved.sms.body", business: business.name, locale: :en)
                                       .split(". ").last.delete_suffix("."))
      expect(notice.body).not_to include("http")
      expect(AuditLog.find_by(action: "registration_approved").actor).to eq(owner)
    end

    it "refuses an identifier taken in ANOTHER business with the limited signal only (Q-F2)" do
      other = create(:business, name: "Secret Salon")
      create(:user, business: other, first_name: "Hidden", phone_number: "01012345678")
      result = review.approve(actor: owner, request_id: request_record.id)
      expect(result.error).to eq(:identifier_unavailable)
      expect(request_record.reload.status).to eq("pending_review")
      audit = AuditLog.find_by(action: "registration_approval_refused")
      expect(audit.metadata).to eq("reason" => "identifier_unavailable", "kind" => "phone_number")
      expect(audit.metadata.to_s).not_to include("Secret", "Hidden", other.id.to_s)
      expect(OrganizationAccess::Identity::RegistrationReview.identifier_available?(request_record)).to be(false)
    end

    it "rejects with a required note and sends nothing (TQ-8)" do
      Messaging::Adapters::Fake.clear!
      expect(review.reject(actor: owner, request_id: request_record.id, note: " ").error).to eq(:note_required)
      expect(review.reject(actor: owner, request_id: request_record.id, note: "No vacancy")).to be_ok
      expect(request_record.reload).to have_attributes(status: "rejected", decision_note: "No vacancy")
      expect(Messaging::Adapters::Fake.inbox).to be_empty
    end

    it "cannot decide another business's request" do
      outsider = create(:user, :owner, business: create(:business))
      expect { review.approve(actor: outsider, request_id: request_record.id) }
        .to raise_error(ActiveRecord::RecordNotFound)
    end

    it "does not decide an expired request" do
      travel 31.days do
        expect(review.approve(actor: owner, request_id: request_record.id).error).to eq(:not_open)
      end
    end
  end

  describe OrganizationAccess::RegistrationHousekeepingJob do
    it "expires pending requests after 30 days and redacts decided ones after 12 months" do
      submit
      pending = RegistrationRequest.last
      travel 31.days do
        described_class.perform_now
        expect(pending.reload.status).to eq("expired")
      end
      travel 14.months do
        described_class.perform_now
        expect(pending.reload).to have_attributes(first_name: nil, last_name: nil, phone_number: nil, contact_digest: nil)
        expect(pending.redacted_at).to be_present
        expect(pending.status).to eq("expired")
      end
    end
  end
end
