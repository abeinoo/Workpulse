require "rails_helper"

# Approving / rejecting a self-service join request from the business
# directory (source "directory"): the employee comes from the applicant's own
# data, only on approval, transactionally and once.
RSpec.describe "Directory join request review" do
  include ActiveJob::TestHelper

  let(:business) { registration_business(name: "Gedo") }
  let!(:owner)   { create(:user, :owner, business: business) }
  let(:review)   { OrganizationAccess::Identity::RegistrationReview.new }

  before { seed_job_titles(business) }

  def approve(request, actor: owner, hire_date: "2026-10-01")
    review.approve(actor: actor, request_id: request.id, hire_date: hire_date)
  end

  it "creates the employee from the applicant's data, with the verified phone as login and copies of the ID photos" do
    request = directory_request_for(business, applicant_notes: "Night shifts preferred")
    expect { @result = approve(request) }.to change(User, :count).by(1)

    expect(@result).to be_ok
    user = @result.record
    expect(user).to have_attributes(
      business: business, first_name: "محمد", last_name: "أحمد علي حسن", phone_number: "+201001234567",
      phone_number_status: "verified", identity_card_number: "29501011234567", date_of_birth: Date.new(1995, 1, 1),
      identity_card_expiry_date: Date.new(2031, 5, 20), hire_date: Date.new(2026, 10, 1),
      emergency_contact_name: "فاطمة حسن", emergency_contact_phone: "01229876543", emergency_contact_relationship: "والدة",
      address: "15 شارع التحرير، الدقي، الجيزة", job_title: nil, permission_role_id: nil
    )
    expect(user.pending_activation?).to be(true)
    expect(user.national_id_front).to be_attached
    expect(user.national_id_back).to be_attached
    expect(user.national_id_front.blob).not_to eq(request.profile.id_front.blob)
    expect(request.reload).to have_attributes(status: "approved", user: user, reviewed_by: owner)
    audit = AuditLog.find_by(action: "registration_approved")
    expect(audit.metadata).to include("source" => "directory", "employee_data" => true, "user_id" => user.id,
                                      "hire_date" => "2026-10-01")
  end

  describe "an unverified request (submitted while contact verification is off)" do
    def unverified_request(**profile_overrides)
      params = ActionController::Parameters.new(join_profile(**profile_overrides)).permit(*RegistrationRequestProfile::PERMITTED)
      result = OrganizationAccess::Identity::RegistrationSubmission.new.submit_directory(business: business, profile_params: params)
      expect(result).to be_ok
      RegistrationRequest.where(business: business).order(:id).last
    end

    it "creates the employee only on approval, with phone and email as logins that stay unverified" do
      request = unverified_request(email: "mona@example.test")
      expect(User.where(identity_card_number: "29501011234567")).to be_empty
      allow(Messaging).to receive(:deliver).and_call_original

      user = approve(request).record
      expect(user).to have_attributes(phone_number: "+201001234567", email: "mona@example.test", hire_date: Date.new(2026, 10, 1))
      expect(user.contact_verified?("phone_number")).to be(false)
      expect(user.contact_verified?("email")).to be(false)
      expect(user.pending_activation?).to be(true)
      expect(AuditLog.find_by(action: "registration_approved").metadata).to include("contact_verified" => false)
      # Only a notice is sent (no link: an administrator sends the account
      # invitation), on a live channel to the applicant's own contact.
      expect(Messaging).to have_received(:deliver).with(hash_including(channel: "email", destination: "mona@example.test"))
    end

    it "sends the approval notice to the phone when there is no email" do
      request = unverified_request
      allow(Messaging).to receive(:deliver).and_call_original
      approve(request)
      expect(Messaging).to have_received(:deliver).with(hash_including(destination: "+201001234567", channel: satisfy { |c| %w[whatsapp sms].include?(c) }))
    end

    it "refuses approval when the applicant's email already belongs to an account" do
      request = unverified_request(email: "taken@example.test")
      create(:user, business: create(:business), email: "taken@example.test")
      expect { @result = approve(request) }.not_to change(User, :count)
      expect(@result.error).to eq(:identifier_unavailable)
      expect(request.reload.status).to eq("pending_review")
    end

    it "is rejected as before, never creating an employee" do
      request = unverified_request
      expect { review.reject(actor: owner, request_id: request.id, note: "Unknown applicant") }.not_to change(User, :count)
      expect(request.reload).to have_attributes(status: "rejected", user: nil)
    end
  end

  describe "the hire date, which only the reviewer gives" do
    it "is required to approve a directory request" do
      request = directory_request_for(business)
      expect(request.profile.hire_date).to be_nil
      expect { @result = approve(request, hire_date: nil) }.not_to change(User, :count)
      expect(@result.error).to eq(:hire_date_required)
      expect(request.reload.status).to eq("pending_review")
      expect(AuditLog.where(action: "registration_approved")).to be_empty
    end

    it "must be a real date after the applicant's date of birth" do
      request = directory_request_for(business)
      expect(approve(request, hire_date: "2026-02-30").error).to eq(:hire_date_invalid)
      expect(approve(request, hire_date: "not a date").error).to eq(:hire_date_invalid)
      expect(approve(request, hire_date: "1995-01-01").error).to eq(:hire_date_before_birth)
      expect(request.reload.status).to eq("pending_review")
    end

    it "may be in the future (an employee who will start later)" do
      request = directory_request_for(business)
      expect(approve(request, hire_date: (Date.current + 30).iso8601).record.hire_date).to eq(Date.current + 30)
    end

    it "is not asked for an invite-link request, which approves as before" do
      link = registration_link_for(business, actor: owner)
      request = RegistrationRequest.create!(
        business: business, registration_link: link, first_name: "Salma", last_name: "Link",
        phone_number: "+201001112223", contact_digest: Verification.digest_destination("+201001112223"),
        verified_channel: "sms", contact_verified_at: Time.current, expires_at: 30.days.from_now
      )
      result = approve(request, hire_date: nil)
      expect(result).to be_ok
      expect(result.record).to have_attributes(first_name: "Salma", hire_date: nil)
    end
  end

  it "uses the verified email as login and adds the applicant's phone" do
    request = directory_request_for(business, email: "mona@example.test")
    user = approve(request).record
    expect(user).to have_attributes(email: "mona@example.test", email_status: "verified", phone_number: "01001234567")
  end

  it "is idempotent: a second approval creates nothing" do
    request = directory_request_for(business)
    expect(approve(request)).to be_ok
    expect { @again = approve(request) }.not_to change(User, :count)
    expect(@again.error).to eq(:not_open)
    expect(AuditLog.where(action: "registration_approved").count).to eq(1)
  end

  it "rolls everything back when the employee model refuses the data (e.g. a national ID now taken)" do
    request = directory_request_for(business)
    create(:user, business: create(:business), identity_card_number: "29501011234567")

    expect { @result = approve(request) }.not_to change(User, :count)
    expect(@result.error).to eq(:invalid)
    expect(@result.record.join).to match(/national|identity/i)
    expect(request.reload.status).to eq("pending_review")
    expect(AuditLog.where(action: "registration_approved")).to be_empty
    expect(ActiveStorage::Attachment.where(record_type: "User")).to be_empty
  end

  it "rejects with a reason and never creates an employee" do
    request = directory_request_for(business)
    expect { review.reject(actor: owner, request_id: request.id, note: "No vacancy") }.not_to change(User, :count)
    expect(request.reload).to have_attributes(status: "rejected", decision_note: "No vacancy", user: nil)
    expect(approve(request).error).to eq(:not_open)
  end

  it "cannot be decided from another business" do
    request = directory_request_for(business)
    outsider = create(:user, :owner, business: create(:business))
    expect { approve(request, actor: outsider) }.to raise_error(ActiveRecord::RecordNotFound)
    expect { review.reject(actor: outsider, request_id: request.id, note: "x") }.to raise_error(ActiveRecord::RecordNotFound)
  end

  describe "database rules" do
    it "requires a link for a link request and allows one open request per contact" do
      expect {
        RegistrationRequest.transaction(requires_new: true) do
          RegistrationRequest.insert!({ business_id: business.id, source: "link", status: "pending_review", first_name: "A", last_name: "B",
                                      phone_number: "+201001234567", contact_digest: "d", verified_channel: "sms",
                                      contact_verified_at: Time.current, expires_at: 1.day.from_now })
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /registration_requests_link_source_has_link/)

      directory_request_for(business)
      expect { RegistrationRequest.transaction(requires_new: true) { directory_request_for(business) } }
        .to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "allows one profile per request" do
      request = directory_request_for(business)
      duplicate = RegistrationRequestProfile.new(join_profile)
      duplicate.registration_request = request
      expect { RegistrationRequest.transaction(requires_new: true) { duplicate.save!(validate: false) } }
        .to raise_error(ActiveRecord::RecordNotUnique)
    end
  end

  describe OrganizationAccess::RegistrationHousekeepingJob do
    it "redacts a decided directory request's profile and purges its ID photos after 12 months" do
      request = directory_request_for(business)
      review.reject(actor: owner, request_id: request.id, note: "No vacancy")
      blob_ids = [ request.profile.id_front.blob.id, request.profile.id_back.blob.id ]

      travel 13.months do
        perform_enqueued_jobs { described_class.perform_now }
      end

      profile = request.reload.profile
      expect(profile.redacted_at).to be_present
      expect(profile.attributes.slice("full_name", "national_id", "phone_number", "date_of_birth", "address")).to all(satisfy { |_, v| v.nil? })
      expect(profile.id_front).not_to be_attached
      expect(ActiveStorage::Blob.where(id: blob_ids)).to be_empty
      expect(request.redacted_at).to be_present
    end
  end
end
