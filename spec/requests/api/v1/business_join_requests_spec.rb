require "rails_helper"

RSpec.describe "API self-service join requests (business directory)", type: :request do
  include ActiveJob::TestHelper

  let(:business) { registration_business(name: "Gedo") }
  let(:phone)    { "+201001234567" }

  before { seed_job_titles(business) }

  def code_for(destination) = otp_code_sent_to(destination)
  def error_fields = join_json.dig("error", "details").map { |d| d["field"] }

  describe "validate" do
    it "accepts valid employee data without storing anything" do
      expect {
        post "/api/v1/business_join_requests/validate",
             params: { business_id: directory_id(business), profile: join_profile.except(:id_front, :id_back) }, as: :json
      }.not_to change { [ RegistrationRequest.count, RegistrationRequestProfile.count, ActiveStorage::Blob.count ] }
      expect(response).to have_http_status(:ok)
      expect(join_json["data"]).to eq("valid" => true)
    end

    it "reports the employee form's own rules per field, in the request's locale" do
      post "/api/v1/business_join_requests/validate",
           params: { business_id: directory_id(business), profile: { full_name: "Mona", national_id: "123" } },
           as: :json, headers: { "Accept-Language" => "ar" }
      expect(response).to have_http_status(:unprocessable_content)
      expect(join_json.dig("error", "code")).to eq("validation_failed")
      expect(error_fields).to include("full_name", "national_id", "date_of_birth", "emergency_contact_phone")
      expect(error_fields).not_to include("id_front", "id_back", "hire_date")
    end

    it "never reveals that a phone number or national ID already belongs to an account (D7)" do
      other = create(:business)
      create(:user, business: other, phone_number: "01001234567", identity_card_number: "29501011234567")
      post "/api/v1/business_join_requests/validate",
           params: { business_id: directory_id(business), profile: join_profile.except(:id_front, :id_back) }, as: :json
      expect(response).to have_http_status(:ok)
    end

    it "refuses a business that is not accepting join requests, and an unknown id" do
      closed = create(:business, phone_country: "EG")
      post "/api/v1/business_join_requests/validate", params: { business_id: directory_id(closed), profile: { full_name: "A B" } }, as: :json
      expect(join_json.dig("error", "details", 0, "code")).to eq("join_request.not_accepting")

      post "/api/v1/business_join_requests/validate", params: { business_id: business.id.to_s, profile: {} }, as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  # The verified route, switched off while OTP delivery is not operational
  # (RegistrationSubmission::DIRECTORY_CONTACT_VERIFICATION); kept tested for when it is restored.
  context "with contact verification on" do
    before { stub_const("OrganizationAccess::Identity::RegistrationSubmission::DIRECTORY_CONTACT_VERIFICATION", true) }

    describe "start" do
      it "sends a code without creating anything, and binds the business into the token" do
        token = start_join(business, phone_number: "01001234567", channel: "sms")
        expect(response).to have_http_status(:accepted)
        expect(token).to be_present
        expect(code_for(phone)).to be_present
        expect(response.body).not_to include(code_for(phone))
        expect(OrganizationAccess::Identity::RegistrationSubmission.directory_payload(token))
          .to include("business_id" => business.id, "kind" => "phone")
        expect(RegistrationRequest.count).to eq(0)
      end

      it "refuses an unknown or forged business id and a business not accepting requests" do
        post "/api/v1/business_join_requests", params: { business_id: business.id.to_s, phone_number: "01001234567" }, as: :json
        expect(response).to have_http_status(:not_found)

        closed = create(:business, phone_country: "EG")
        start_join(closed, phone_number: "01001234567")
        expect(response).to have_http_status(:unprocessable_content)
        expect(join_json.dig("error", "details", 0, "code")).to eq("join_request.not_accepting")
      end

      it "uses the same answer whether or not the contact already has an account" do
        create(:user, business: create(:business), email: "taken@example.test")
        start_join(business, email: "taken@example.test")
        taken = [ response.status, join_json["data"].except("challenge_token", "expires_at", "resend_available_at") ]
        start_join(business, email: "free@example.test")
        free = [ response.status, join_json["data"].except("challenge_token", "expires_at", "resend_available_at", "destination_hint") ]
        expect(taken.first).to eq(free.first)
        expect(taken.last.except("destination_hint")).to eq(free.last)
      end
    end

    describe "verify" do
      it "creates a pending request with the applicant's data and ID photos, and no account" do
        token = start_join(business, phone_number: "01001234567", channel: "sms")
        expect {
          verify_join(token, code_for(phone), profile: join_profile(applicant_notes: "Available from January"))
        }.not_to change(User, :count)

        expect(response).to have_http_status(:accepted)
        expect(join_json["data"]).to eq("status" => "submitted")
        request = RegistrationRequest.sole
        expect(request).to have_attributes(business: business, source: "directory", registration_link: nil,
                                           status: "pending_review", phone_number: phone, first_name: "محمد",
                                           last_name: "أحمد علي حسن", verified_channel: "sms")
        expect(request.profile).to have_attributes(national_id: "29501011234567", applicant_notes: "Available from January",
                                                   job_title: nil)
        expect(request.profile.id_front).to be_attached
        expect(request.profile.id_back).to be_attached
      end

      it "never takes a hire date from the applicant (the reviewer sets it at approval)" do
        token = start_join(business, phone_number: "01001234567", channel: "sms")
        verify_join(token, code_for(phone), profile: join_profile.merge(hire_date: "2026-10-01"))
        expect(response).to have_http_status(:accepted)
        expect(RegistrationRequest.sole.profile.hire_date).to be_nil
      end

      it "takes the business from the challenge token, never from the client" do
        other = registration_business(name: "Other")
        token = start_join(business, phone_number: "01001234567", channel: "sms")
        post "/api/v1/business_join_requests/verify",
             params: { challenge_token: token, otp_code: code_for(phone), business_id: directory_id(other),
                       profile: join_profile.merge(business_id: other.id) }
        expect(response).to have_http_status(:accepted)
        expect(RegistrationRequest.sole.business).to eq(business)
      end

      it "reports invalid data or missing photos without spending the code" do
        token = start_join(business, phone_number: "01001234567", channel: "sms")
        verify_join(token, code_for(phone), profile: join_profile.except(:id_back).merge(national_id: "12"))
        expect(response).to have_http_status(:unprocessable_content)
        expect(error_fields).to include("national_id", "id_back")

        verify_join(token, code_for(phone))
        expect(response).to have_http_status(:accepted)
        expect(RegistrationRequest.count).to eq(1)
      end

      it "refuses a document that is not an image" do
        token = start_join(business, phone_number: "01001234567", channel: "sms")
        verify_join(token, code_for(phone), profile: join_profile(id_front: id_photo("test_document.pdf", "application/pdf")))
        expect(response).to have_http_status(:unprocessable_content)
        expect(error_fields).to eq([ "id_front" ])
        expect(RegistrationRequest.count).to eq(0)
      end

      it "requires the profile's phone to be the verified phone" do
        token = start_join(business, phone_number: "01001234567", channel: "sms")
        verify_join(token, code_for(phone), profile: join_profile(phone_number: "01009999999"))
        expect(response).to have_http_status(:unprocessable_content)
        expect(error_fields).to eq([ "phone_number" ])
      end

      it "accepts an email verification with any valid phone in the profile" do
        token = start_join(business, email: "mona@example.test")
        verify_join(token, code_for("mona@example.test"))
        expect(response).to have_http_status(:accepted)
        expect(RegistrationRequest.sole).to have_attributes(email: "mona@example.test", phone_number: nil)
      end

      it "refuses a wrong code and a tampered token, creating nothing" do
        token = start_join(business, phone_number: "01001234567", channel: "sms")
        verify_join(token, "000000")
        expect(join_json.dig("error", "details", 0, "code")).to start_with("otp.")
        verify_join("#{token}x", code_for(phone))
        expect(join_json.dig("error", "details", 0, "code")).to eq("otp.not_found")
        expect(RegistrationRequest.count).to eq(0)
      end

      it "keeps one open request per contact and business (still answering submitted)" do
        2.times do
          token = start_join(business, phone_number: "01001234567", channel: "sms")
          verify_join(token, code_for(phone))
          expect(response).to have_http_status(:accepted)
        end
        expect(RegistrationRequest.where(business: business).count).to eq(1)
        expect(RegistrationRequestProfile.count).to eq(1)
      end

      it "lets the same person ask to join another business" do
        other = registration_business(name: "Other")
        seed_job_titles(other)
        [ business, other ].each do |target|
          token = start_join(target, phone_number: "01001234567", channel: "sms")
          verify_join(token, code_for(phone))
        end
        expect(RegistrationRequest.pluck(:business_id)).to contain_exactly(business.id, other.id)
      end

      it "creates neither the request nor the profile when the profile cannot be saved (one transaction)" do
        token = start_join(business, phone_number: "01001234567", channel: "sms")
        code = code_for(phone)
        allow_any_instance_of(RegistrationRequestProfile).to receive(:save!)
          .and_raise(ActiveRecord::RecordInvalid.new(RegistrationRequestProfile.new))
        verify_join(token, code)
        expect(response).to have_http_status(:unprocessable_content)
        expect(RegistrationRequest.count).to eq(0)
        expect(RegistrationRequestProfile.count).to eq(0)

        # Nothing was kept; the applicant simply starts again.
        allow_any_instance_of(RegistrationRequestProfile).to receive(:save!).and_call_original
        token = start_join(business, phone_number: "01001234567", channel: "sms")
        verify_join(token, code_for(phone))
        expect(response).to have_http_status(:accepted)
        expect(RegistrationRequest.sole.profile).to be_present
      end
    end

    describe "resend and status" do
      it "work with the directory challenge token" do
        token = start_join(business, phone_number: "01001234567", channel: "sms")
        post "/api/v1/business_join_requests/status", params: { challenge_token: token }, as: :json
        expect(response).to have_http_status(:ok)
        expect(response.headers["Cache-Control"]).to include("no-store")
        expect(join_json.dig("data", "challenge_token")).to eq(token)

        post "/api/v1/registration_requests/status", params: { challenge_token: token }, as: :json
        expect(join_json.dig("error", "details", 0, "code")).to eq("otp.not_found")
      end
    end

    describe "rate limiting" do
      around do |example|
        original = Rails.cache
        Rails.cache = ActiveSupport::Cache::MemoryStore.new
        example.run
      ensure
        Rails.cache = original
      end

      it "allows 5 starts per IP and contact per 15 minutes" do
        5.times { start_join(business, phone_number: "01001234567", channel: "sms", headers: { "REMOTE_ADDR" => "10.1.1.1" }) }
        expect(response).not_to have_http_status(:too_many_requests)
        start_join(business, phone_number: "01001234567", channel: "sms", headers: { "REMOTE_ADDR" => "10.1.1.1" })
        expect(response).to have_http_status(:too_many_requests)
      end

      it "limits verification attempts per IP" do
        30.times { verify_join("bad", "000000", headers: { "REMOTE_ADDR" => "10.1.1.2" }) }
        verify_join("bad", "000000", headers: { "REMOTE_ADDR" => "10.1.1.2" })
        expect(response).to have_http_status(:too_many_requests)
      end
    end
  end
end
