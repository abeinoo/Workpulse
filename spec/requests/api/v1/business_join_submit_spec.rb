require "rails_helper"

# The temporary direct join request (2026-12-25, while OTP delivery is not
# operational): no code; the request is stored with NO verified contact, and
# duplicates are refused by the applicant's own identifiers.
RSpec.describe "API direct join request without contact verification", type: :request do
  let(:business) { registration_business(name: "Gedo") }

  before { seed_job_titles(business) }

  def join_requests = RegistrationRequest.where(business: business)
  def error_fields = join_json.dig("error", "details").map { |d| d["field"] }

  it "creates a pending, unverified request with the applicant's data and ID photos, and no account" do
    expect {
      submit_join(business, profile: join_profile(email: "Mona@Example.test", applicant_notes: "From January"))
    }.not_to change(User, :count)

    expect(response).to have_http_status(:accepted)
    expect(join_json["data"]).to eq("status" => "submitted")
    request = join_requests.sole
    expect(request).to have_attributes(source: "directory", status: "pending_review", registration_link: nil,
                                       phone_number: "+201001234567", email: nil, first_name: "محمد",
                                       verified_channel: nil, contact_verified_at: nil)
    expect(request.contact_verified?).to be(false)
    expect(request.contact_digest).to eq(Verification.digest_destination("+201001234567"))
    expect(request.profile).to have_attributes(email: "mona@example.test", applicant_notes: "From January", hire_date: nil)
    expect(request.profile.id_front).to be_attached
    expect(request.profile.id_back).to be_attached
    expect(Verification::Challenge.count).to eq(0)
  end

  it "reports invalid data, a missing phone and missing photos per field, creating nothing" do
    submit_join(business, profile: join_profile(full_name: "Mona", phone_number: "", email: "not-an-email").except(:id_back))
    expect(response).to have_http_status(:unprocessable_content)
    expect(error_fields).to include("full_name", "phone_number", "email", "id_back")
    expect(join_requests).to be_empty
  end

  describe "duplicates (answered 'submitted' all the same, D7)" do
    before { submit_join(business, profile: join_profile(email: "mona@example.test")) }

    it "keeps one open request per phone number" do
      submit_join(business, profile: join_profile(national_id: "29912311234567", phone_number: "0100 123 4567"))
      expect(response).to have_http_status(:accepted)
      expect(join_requests.count).to eq(1)
    end

    it "keeps one open request per national ID, whatever the phone" do
      submit_join(business, profile: join_profile(phone_number: "01009998887"))
      expect(response).to have_http_status(:accepted)
      expect(join_requests.count).to eq(1)
    end

    it "keeps one open request per email" do
      submit_join(business, profile: join_profile(phone_number: "01009998887", national_id: "29912311234567", email: "MONA@example.test"))
      expect(join_requests.count).to eq(1)
    end

    it "waits 7 days after a rejection, by phone or national ID" do
      owner = create(:user, :owner, business: business)
      OrganizationAccess::Identity::RegistrationReview.new.reject(actor: owner, request_id: join_requests.sole.id, note: "No vacancy")
      submit_join(business, profile: join_profile(phone_number: "01009998887"))
      submit_join(business, profile: join_profile(national_id: "29912311234567"))
      expect(join_requests.count).to eq(1)

      travel_to(8.days.from_now) { submit_join(business) }
      expect(join_requests.pending_review.count).to eq(1)
    end

    it "lets a different person apply, and the same person apply to another business" do
      submit_join(business, profile: join_profile(phone_number: "01009998887", national_id: "29912311234567"))
      other = registration_business(name: "Other")
      submit_join(other)
      expect(join_requests.count).to eq(2)
      expect(RegistrationRequest.where(business: other).count).to eq(1)
    end
  end

  it "binds the request to the business of the signed directory id, never to a client value" do
    other = registration_business(name: "Other")
    submit_join(business, profile: join_profile.merge(business_id: other.id))
    expect(join_requests.count).to eq(1)
    expect(RegistrationRequest.where(business: other)).to be_empty

    submit_join(other.id.to_s)
    expect(response).to have_http_status(:not_found)
    submit_join("#{directory_id(other)}x")
    expect(response).to have_http_status(:not_found)
  end

  it "refuses a business that is not accepting join requests" do
    closed = create(:business, name: "Closed")
    submit_join(closed)
    expect(response).to have_http_status(:unprocessable_content)
    expect(join_json.dig("error", "details", 0, "code")).to eq("join_request.not_accepting")
    expect(RegistrationRequest.count).to eq(0)
  end

  it "switches the code steps off, and itself off once contact verification is back" do
    post "/api/v1/business_join_requests", params: { business_id: directory_id(business), phone_number: "01001234567" }, as: :json
    expect(response).to have_http_status(:not_found)
    %w[resend status verify].each do |step|
      post "/api/v1/business_join_requests/#{step}", params: { challenge_token: "x", otp_code: "1" }, as: :json
      expect(response).to have_http_status(:not_found), step
    end

    stub_const("OrganizationAccess::Identity::RegistrationSubmission::DIRECTORY_CONTACT_VERIFICATION", true)
    submit_join(business)
    expect(response).to have_http_status(:not_found)
    expect(RegistrationRequest.count).to eq(0)
  end

  it "leaves the invite-link route verified-only" do
    link = registration_link_for(business)
    expect {
      RegistrationRequest.create!(business: business, registration_link: link, first_name: "A", last_name: "B",
                                  phone_number: "+201001112223", contact_digest: "d", expires_at: 1.day.from_now)
    }.to raise_error(ActiveRecord::StatementInvalid, /registration_requests_link_verified/)
  end

  describe "rate limiting" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original
    end

    it "allows 5 submissions per IP and phone number per 15 minutes" do
      5.times { submit_join(business, headers: { "REMOTE_ADDR" => "10.1.2.1" }) }
      expect(response).not_to have_http_status(:too_many_requests)
      submit_join(business, headers: { "REMOTE_ADDR" => "10.1.2.1" })
      expect(response).to have_http_status(:too_many_requests)
    end
  end
end
