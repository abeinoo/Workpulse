require "rails_helper"

# "Accept Employee Join Requests" (2026-12-28): the business's own decision,
# enforced server-side by the directory, validate and submit — independent of
# the OTP flow switches and of messaging.
RSpec.describe "API directory join requests follow the business's setting", type: :request do
  let(:business) { create(:business, name: "Gedo Salon", phone_country: "EG") }

  before { seed_job_titles(business) }

  def search_entry
    get "/api/v1/business_directory", params: { q: "Gedo" }
    join_json["data"].find { |b| b["name"] == "Gedo Salon" }
  end

  def refusal_code = join_json.dig("error", "details", 0, "code")

  it "is off by default: listed as not accepting, and validate / submit refuse direct API calls" do
    expect(search_entry["accepting_requests"]).to be(false)

    post "/api/v1/business_join_requests/validate",
         params: { business_id: directory_id(business), profile: join_profile.except(:id_front, :id_back) }, as: :json
    expect(response).to have_http_status(:unprocessable_content)
    expect(join_json.dig("error", "code")).to eq("business_rule_violation")
    expect(refusal_code).to eq("join_request.not_accepting")

    expect { submit_join(business) }.not_to change(RegistrationRequest, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect(refusal_code).to eq("join_request.not_accepting")
  end

  it "accepts requests once the business turns it on, with every OTP switch still off" do
    accept_join_requests(business)
    expect(business.reload.otp_flow_overrides).to eq({})
    expect(OrganizationAccess::Identity::RegistrationSubmission.available?(business)).to be(false)

    expect(search_entry["accepting_requests"]).to be(true)
    expect { submit_join(business) }.to change(RegistrationRequest, :count).by(1)
    expect(response).to have_http_status(:accepted)
  end

  it "is not turned on by the OTP registration switches" do
    enable_otp_flow(business, :registration, :account_activation)

    expect(search_entry["accepting_requests"]).to be(false)
    expect { submit_join(business) }.not_to change(RegistrationRequest, :count)
    expect(refusal_code).to eq("join_request.not_accepting")
  end

  it "refuses a request sent after the business turned it off, and keeps earlier requests exactly as they were" do
    accept_join_requests(business)
    submit_join(business)
    pending = RegistrationRequest.sole
    before = pending.attributes.merge("profile" => pending.profile.attributes)

    owner = create(:user, :owner, business: business)
    business.update!(owner_id: owner.id)
    expect(OrganizationAccess::JoinRequestIntakeSetting.call(business_id: business.id, actor: owner, accepting: false)).to be_ok

    expect { submit_join(business, profile: join_profile(phone_number: "01009998887", national_id: "29601011234568")) }
      .not_to change(RegistrationRequest, :count)
    expect(refusal_code).to eq("join_request.not_accepting")
    pending.reload
    expect(pending.attributes.merge("profile" => pending.profile.attributes)).to eq(before)
    expect(pending.status).to eq("pending_review")
  end

  it "names the refusal by its own detail code, with an English and an Arabic message (3asb words it by the code)" do
    post "/api/v1/business_join_requests/validate",
         params: { business_id: directory_id(business), profile: { full_name: "A B" } }, as: :json
    expect(join_json.dig("error", "message")).to eq(I18n.t("api.business_join_requests.not_accepting", locale: :en))
    expect(I18n.t("api.business_join_requests.not_accepting", locale: :ar, raise: true)).to include("لا تقبل")
  end

  it "does not list an inactive business as accepting, whatever its setting" do
    accept_join_requests(business)
    business.update!(active: false)
    expect(OrganizationAccess::JoinRequestIntake.accepting?(business)).to be(false)
  end
end
