require "rails_helper"

RSpec.describe "Employee Add Requests: review of invite-link requests, and the link page", type: :request do
  let(:business) { registration_business }
  let!(:owner) { create(:user, :owner, business: business) }
  let!(:link) { registration_link_for(business, actor: owner) }
  let!(:request_record) do
    RegistrationRequest.create!(business: business, registration_link: link, first_name: "Mona", last_name: "Ali",
                                phone_number: "+201012345678", contact_digest: Verification.digest_destination("+201012345678"),
                                verified_channel: "sms", contact_verified_at: Time.current, expires_at: 30.days.from_now)
  end

  it "lists and approves for an all-branches reviewer" do
    reviewer = registration_reviewer(business)
    sign_in reviewer
    get employee_data_requests_path
    expect(response.body).to include("Mona Ali")
    post approve_employee_data_requests_join_request_path(request_record)
    expect(response).to redirect_to(employee_data_requests_join_request_path(request_record))
    expect(request_record.reload.status).to eq("approved")
    expect(User.find_by(phone_number: "+201012345678").business).to eq(business)
  end

  it "shows only the limited availability signal when the identifier is taken elsewhere (Q-F2)" do
    other = create(:business, name: "Secret Salon")
    create(:user, business: other, first_name: "Hidden", last_name: "Person", phone_number: "01012345678")
    sign_in owner
    get employee_data_requests_join_request_path(request_record)
    expect(response.body).to include(I18n.t("registration.review.errors.identifier_unavailable"))
    expect(response.body).not_to include("Secret Salon", "Hidden", "Person")
    # The approval stays visible but cannot be submitted, with the reason beside it.
    approve = Nokogiri::HTML(response.body).at_css('[data-testid="approve-form"] input[type=submit]')
    expect(approve["value"]).to eq(I18n.t("registration.review.approve"))
    expect(approve["disabled"]).to be_present

    post approve_employee_data_requests_join_request_path(request_record)
    expect(flash[:alert]).to eq(I18n.t("registration.review.errors.identifier_unavailable"))
    expect(request_record.reload.status).to eq("pending_review")
  end

  describe "limited availability signal permission matrix (Q-F2, audit L2)" do
    before do
      create(:user, business: create(:business, name: "Secret Salon"), first_name: "Hidden", phone_number: "01012345678")
    end

    def reviewer_with(*perms)
      role = create(:permission_role, business: business, permissions: %w[view_employee_requests view_all_employee_requests] + perms,
                                      permission_scopes: { "view_all_employee_requests" => "all_branches" })
      create(:user, business: business, permission_role: role)
    end

    def signal_shown?
      response.body.include?(I18n.t("registration.review.errors.identifier_unavailable"))
    end

    it "is shown to a reviewer who may approve" do
      sign_in reviewer_with("approve_employee_requests")
      get employee_data_requests_join_request_path(request_record)
      expect(signal_shown?).to be(true)
    end

    it "is shown to a reviewer who may reject" do
      sign_in reviewer_with("reject_employee_requests")
      get employee_data_requests_join_request_path(request_record)
      expect(signal_shown?).to be(true)
    end

    it "is never shown to a view-only reviewer" do
      sign_in reviewer_with
      get employee_data_requests_join_request_path(request_record)
      expect(response).to have_http_status(:ok)
      expect(signal_shown?).to be(false)
      expect(response.body).not_to include("Secret Salon", "Hidden")
    end
  end

  it "refuses reviewers without an All Branches scope or the decision permission" do
    sign_in registration_reviewer(business, scope: "selected_branches")
    # The unified list is theirs (an Employee Add Request permission), but no join / invite-link request is (TQ-3).
    get employee_data_requests_path
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Mona Ali")
    get employee_data_requests_join_request_path(request_record)
    expect(response).to have_http_status(:not_found).or redirect_to(root_path)

    role = create(:permission_role, business: business, permissions: %w[view_employee_requests view_all_employee_requests],
                                    permission_scopes: { "view_all_employee_requests" => "all_branches" })
    viewer = create(:user, business: business, permission_role: role)
    sign_in viewer
    post approve_employee_data_requests_join_request_path(request_record)
    expect(request_record.reload.status).to eq("pending_review")
  end

  it "never shows another business's request" do
    sign_in registration_reviewer(create(:business))
    get employee_data_requests_join_request_path(request_record)
    expect(response).to have_http_status(:not_found).or redirect_to(root_path)
  end

  it "rejects with a reason" do
    sign_in owner
    post reject_employee_data_requests_join_request_path(request_record), params: { decision_note: "No vacancy" }
    expect(response).to redirect_to(employee_data_requests_path)
    expect(request_record.reload.status).to eq("rejected")
  end

  it "builds the link, QR and approval notice from the configured host, never the request Host (audit L5)" do
    sign_in owner
    get admin_registration_link_path, headers: { "Host" => "evil.example.net" }
    expect(response.body).to include("http://example.com/join?registration_token=")
    expect(response.body).not_to include("evil.example.net/join")
    post approve_employee_data_requests_join_request_path(request_record), headers: { "Host" => "evil.example.net" }
    notice = Messaging::Adapters::Fake.last_to("+201012345678").body
    # The approval notice carries no link (one-time-code activation retired
    # 2026-12-27; the administrator sends an account invitation).
    expect(notice).not_to include("http")
    expect(notice).not_to include("evil.example.net")
  end

  it "answers a link request with a clear message, not an error, while encryption is not configured" do
    allow(EncryptionReadiness).to receive(:ready?).and_return(false)
    sign_in owner
    post rotate_admin_registration_link_path
    expect(response).to redirect_to(admin_registration_link_path)
    expect(flash[:alert]).to eq(I18n.t("registration.links.encryption_unavailable"))
    expect(BusinessRegistrationLink.resolve(link.token)).to eq(link) # the active link is untouched
  end

  it "shows the link and QR code and rotates them" do
    sign_in owner
    get admin_registration_link_path
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.body).to include(link.token)
    expect(response.body).to include("data:image/png;base64,")
    post rotate_admin_registration_link_path
    expect(BusinessRegistrationLink.resolve(link.token)).to be_nil
  end
end
