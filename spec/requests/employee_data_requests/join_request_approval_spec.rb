require "rails_helper"

# Regression (2026-12-25): on the unified join-request page the Approve action
# disappeared without explanation whenever the applicant's contact already
# belonged to an account (Q-F2 signal), which looked like a missing button.
# Authorized reviewers now always see the approval with its hire date; the
# decision itself is still RegistrationReview's under RegistrationRequestPolicy.
RSpec.describe "Employee Add Requests: approving a self-service join request", type: :request do
  let(:business) { registration_business(name: "Gedo") }
  let!(:owner)   { create(:user, :owner, business: business) }
  let(:profile_params) do
    ActionController::Parameters.new(join_profile(phone_number: "01007776665", national_id: "29912311234567",
                                                  email: "mona@example.test")).permit(*RegistrationRequestProfile::PERMITTED)
  end
  # A real directory submission: unverified contact, both ID photos.
  let!(:request_record) do
    seed_job_titles(business)
    OrganizationAccess::Identity::RegistrationSubmission.new.submit_directory(business: business, profile_params: profile_params)
    RegistrationRequest.where(business: business, source: "directory").sole
  end

  def page = Nokogiri::HTML(response.body)
  def approve_form = page.at_css('[data-testid="approve-form"]')
  def approve_button = approve_form&.at_css("input[type=submit]")
  def reject_form = page.at_css("form[action='#{reject_employee_data_requests_join_request_path(request_record)}']")
  def applicant = User.find_by(identity_card_number: "29912311234567")

  describe "an authorized reviewer" do
    let(:reviewer) { registration_reviewer(business, :review_employee_requests) }

    before { sign_in reviewer }

    it "sees both Approve (with the hire date) and Reject" do
      get employee_data_requests_join_request_path(request_record)

      expect(approve_form["action"]).to eq(approve_employee_data_requests_join_request_path(request_record))
      expect(approve_form.at_css("input[type=date][name=hire_date][required]")).to be_present
      expect(approve_button["value"]).to eq(I18n.t("registration.review.approve"))
      expect(approve_button["disabled"]).to be_nil
      expect(reject_form).to be_present
      expect(page.at_css('[data-testid="approve-blocked"]')).to be_nil
    end

    it "approves into an employee with the applicant's data and both ID photos, contacts unverified, audited" do
      expect(applicant).to be_nil

      expect {
        post approve_employee_data_requests_join_request_path(request_record), params: { hire_date: "2026-12-01" }
      }.to change(User, :count).by(1)

      expect(response).to redirect_to(employee_data_requests_join_request_path(request_record))
      expect(flash[:notice]).to eq(I18n.t("registration.review.approved"))
      expect(request_record.reload).to have_attributes(status: "approved", reviewed_by: reviewer, user: applicant)
      expect(request_record.verified_channel).to be_nil

      expect(applicant).to have_attributes(business: business, hire_date: Date.new(2026, 12, 1), email: "mona@example.test",
                                           phone_number_verified_at: nil, email_verified_at: nil)
      expect(PhoneNumber.equivalent?(applicant.phone_number, "+201007776665")).to be(true)
      expect([ applicant.national_id_front, applicant.national_id_back ]).to all(be_attached)
      # The applicant's details stay on the request.
      expect(request_record.profile).to have_attributes(national_id: "29912311234567", email: "mona@example.test")
      expect(request_record.profile.id_front).to be_attached
      expect(AuditLog.where(auditable: request_record, action: "registration_approved", actor_id: reviewer.id)).to exist
    end

    it "still requires the hire date" do
      post approve_employee_data_requests_join_request_path(request_record)
      expect(flash[:alert]).to eq(I18n.t("registration.review.errors.hire_date_required"))
      expect(request_record.reload.status).to eq("pending_review")
      expect(applicant).to be_nil
    end

    it "rejects with a reason, creating no employee" do
      expect {
        post reject_employee_data_requests_join_request_path(request_record), params: { decision_note: "No vacancy" }
      }.not_to change(User, :count)
      expect(response).to redirect_to(employee_data_requests_path)
      expect(request_record.reload).to have_attributes(status: "rejected", decision_note: "No vacancy")
      expect(AuditLog.where(auditable: request_record, action: "registration_rejected", actor_id: reviewer.id)).to exist
    end

    context "when the applicant's phone is already another account's login" do
      before { create(:user, business: business, phone_number: "01007776665") }

      it "keeps Approve visible but disabled, saying why and what to do, and Reject available" do
        get employee_data_requests_join_request_path(request_record)

        expect(approve_button["disabled"]).to be_present
        expect(approve_button["aria-describedby"]).to eq("reg-approve-blocked")
        blocked = page.at_css('[data-testid="approve-blocked"]').text
        expect(blocked).to include(I18n.t("registration.review.approve_blocked_title"),
                                   I18n.t("registration.review.errors.identifier_unavailable"),
                                   I18n.t("registration.review.approve_blocked_next"))
        expect(reject_form).to be_present
      end

      it "is still refused by RegistrationReview if submitted anyway" do
        expect {
          post approve_employee_data_requests_join_request_path(request_record), params: { hire_date: "2026-12-01" }
        }.not_to change(User, :count)
        expect(flash[:alert]).to eq(I18n.t("registration.review.errors.identifier_unavailable"))
        expect(request_record.reload.status).to eq("pending_review")
      end
    end
  end

  describe "a reviewer who may reject but not approve" do
    let(:reviewer) do
      role = create(:permission_role, business: business,
                                      permissions: %w[view_employee_requests view_all_employee_requests reject_employee_requests],
                                      permission_scopes: { "view_all_employee_requests" => "all_branches" })
      create(:user, business: business, permission_role: role)
    end

    before { sign_in reviewer }

    it "sees Reject and why Approve is not offered" do
      get employee_data_requests_join_request_path(request_record)
      expect(approve_form).to be_nil
      expect(page.at_css('[data-testid="approve-not-permitted"]').text).to eq(I18n.t("registration.review.approve_not_permitted"))
      expect(reject_form).to be_present
    end

    it "cannot approve" do
      expect {
        post approve_employee_data_requests_join_request_path(request_record), params: { hire_date: "2026-12-01" }
      }.not_to change(User, :count)
      expect(response).to redirect_to(root_path)
      expect(request_record.reload.status).to eq("pending_review")
    end
  end

  describe "unauthorized reviewers" do
    it "cannot see or approve without an all-branches scope (TQ-3)" do
      sign_in registration_reviewer(business, scope: "selected_branches")
      get employee_data_requests_join_request_path(request_record)
      expect(response).to have_http_status(:not_found).or redirect_to(root_path)
      expect {
        post approve_employee_data_requests_join_request_path(request_record), params: { hire_date: "2026-12-01" }
      }.not_to change(User, :count)
      expect(request_record.reload.status).to eq("pending_review")
    end

    it "cannot approve with view permissions only, and sees no decision actions" do
      role = create(:permission_role, business: business, permissions: %w[view_employee_requests view_all_employee_requests],
                                      permission_scopes: { "view_all_employee_requests" => "all_branches" })
      sign_in create(:user, business: business, permission_role: role)
      get employee_data_requests_join_request_path(request_record)
      expect(approve_form).to be_nil
      expect(reject_form).to be_nil
      expect {
        post approve_employee_data_requests_join_request_path(request_record), params: { hire_date: "2026-12-01" }
      }.not_to change(User, :count)
      expect(request_record.reload.status).to eq("pending_review")
    end

    it "cannot approve another business's request" do
      sign_in create(:user, :owner, business: create(:business))
      expect {
        post approve_employee_data_requests_join_request_path(request_record), params: { hire_date: "2026-12-01" }
      }.not_to change(User, :count)
      expect(response).to have_http_status(:not_found).or redirect_to(root_path)
      expect(request_record.reload.status).to eq("pending_review")
    end
  end
end
