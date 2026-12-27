require "rails_helper"

RSpec.describe "Employee Add Requests: review of self-service join requests", type: :request do
  include ActiveJob::TestHelper

  let(:business) { registration_business(name: "Gedo") }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:request_record) do
    seed_job_titles(business)
    directory_request_for(business, applicant_notes: "Available from January")
  end

  it "shows the applicant's employee data, ID photos and checks to a reviewer in reviewer mode" do
    sign_in registration_reviewer(business, :review_employee_requests)
    get employee_data_requests_join_request_path(request_record)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("29501011234567", "فاطمة حسن", "Available from January")
    expect(response.body).to include(I18n.t("employee_data_requests.sources.directory"))
    expect(response.body).to include(document_employee_data_requests_join_request_path(request_record, side: :front))
    expect(response.body).to include('data-testid="verification-checks"')

    get document_employee_data_requests_join_request_path(request_record, side: :front)
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("image/png")
    expect(response.headers["Cache-Control"]).to include("no-store")
  end

  it "says plainly when the applicant's contact was not verified, and shows the applicant's email" do
    params = ActionController::Parameters.new(join_profile(phone_number: "01007776665", national_id: "29912311234567",
                                                           email: "mona@example.test")).permit(*RegistrationRequestProfile::PERMITTED)
    OrganizationAccess::Identity::RegistrationSubmission.new.submit_directory(business: business, profile_params: params)
    unverified = RegistrationRequest.where(business: business, verified_channel: nil).sole

    sign_in owner
    get employee_data_requests_join_request_path(unverified)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('[data-testid="contact-unverified"]').text).to eq(I18n.t("registration.review.contact_unverified"))
    expect(page.at_css('[data-testid="field-email"]').text.strip).to eq("mona@example.test")
    verified_badge = I18n.t("registration.review.contact_verified", channel: "").strip
    expect(page.css(".badge-success").map { |badge| badge.text.strip }).not_to include(a_string_starting_with(verified_badge))

    get employee_data_requests_join_request_path(request_record)
    expect(Nokogiri::HTML(response.body).at_css('[data-testid="contact-unverified"]')).to be_nil
  end

  it "keeps the ID photos from a reviewer without review_employee_requests" do
    sign_in registration_reviewer(business)
    get employee_data_requests_join_request_path(request_record)
    expect(response.body).to include("29501011234567")
    expect(response.body).not_to include(document_employee_data_requests_join_request_path(request_record, side: :front))

    get document_employee_data_requests_join_request_path(request_record, side: :front)
    expect(response).to redirect_to(root_path)
  end

  describe "outsiders" do
    let(:outsider) { create(:user, :owner, business: create(:business)) }

    it "cannot see another business's request" do
      sign_in outsider
      get employee_data_requests_join_request_path(request_record)
      expect(response).to have_http_status(:not_found).or redirect_to(root_path)
    end

    it "cannot open another business's ID photos" do
      sign_in outsider
      get document_employee_data_requests_join_request_path(request_record, side: :back)
      expect(response).to have_http_status(:not_found).or redirect_to(root_path)
      expect(response.media_type).not_to eq("image/png")
    end

    it "cannot approve another business's request" do
      sign_in outsider
      post approve_employee_data_requests_join_request_path(request_record)
      expect(response).to have_http_status(:not_found).or redirect_to(root_path)
      expect(request_record.reload.status).to eq("pending_review")
    end

    it "cannot approve without the reviewer permissions (staff of the same business)" do
      sign_in create(:user, business: business)
      post approve_employee_data_requests_join_request_path(request_record)
      expect(response).to have_http_status(:not_found).or redirect_to(root_path)
      expect(request_record.reload.status).to eq("pending_review")
      expect(User.where(identity_card_number: "29501011234567")).to be_empty
    end
  end

  it "asks the reviewer for the hire date on the approval form" do
    sign_in owner
    get employee_data_requests_join_request_path(request_record)
    page = Nokogiri::HTML(response.body)
    form = page.at_css("form[action='#{approve_employee_data_requests_join_request_path(request_record)}']")
    expect(form.at_css("input[type=date][name=hire_date][required]")).to be_present
    expect(form.at_css("label[for=hire_date]").text).to eq(I18n.t("registration.review.hire_date"))
  end

  it "approves into a full employee with the reviewer's hire date, and explains a refusal" do
    sign_in owner
    post approve_employee_data_requests_join_request_path(request_record)
    expect(flash[:alert]).to eq(I18n.t("registration.review.errors.hire_date_required"))
    expect(request_record.reload.status).to eq("pending_review")

    create(:user, business: create(:business), identity_card_number: "29501011234567")
    post approve_employee_data_requests_join_request_path(request_record), params: { hire_date: "2026-11-15" }
    expect(flash[:alert]).to start_with(I18n.t("registration.review.errors.employee_invalid", errors: "").strip)
    expect(request_record.reload.status).to eq("pending_review")

    User.find_by(identity_card_number: "29501011234567").update_columns(identity_card_number: "29912311234567")
    post approve_employee_data_requests_join_request_path(request_record), params: { hire_date: "2026-11-15" }
    expect(flash[:notice]).to eq(I18n.t("registration.review.approved"))
    expect(request_record.reload.user).to have_attributes(identity_card_number: "29501011234567", business: business,
                                                           hire_date: Date.new(2026, 11, 15))
  end

  it "rejects with a reason without creating an employee" do
    sign_in owner
    expect {
      post reject_employee_data_requests_join_request_path(request_record), params: { decision_note: "No vacancy" }
    }.not_to change(User, :count)
    expect(request_record.reload.status).to eq("rejected")
  end
end
