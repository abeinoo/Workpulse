# Review of self-service join and invite-link requests (RegistrationRequest),
# inside the one Employee Add Requests experience (consolidated 2026-12-25;
# the separate /admin/registration_requests page is gone and its GET links
# redirect here). The workflow itself is unchanged and stays Organization &
# Access's: RegistrationRequestPolicy decides every action (D4 permission
# codes, TQ-3 all-branches rule, Q-F2 limited signal) and RegistrationReview
# is the only path that approves or rejects. Orchestration only.
class EmployeeDataRequests::JoinRequestsController < ApplicationController
  include ActiveStorage::Streaming

  before_action :authenticate_user!
  # HTML only — as for Employee Add Requests: no JSON/XML of personal data.
  before_action :reject_data_formats

  def show
    @request_record = policy_scope(RegistrationRequest)
                        .includes(:reviewed_by, profile: [ { id_front_attachment: :blob }, { id_back_attachment: :blob } ])
                        .find(params[:id])
    authorize @request_record
    @profile = @request_record.profile unless @request_record.profile&.redacted?
    @may_review_documents = @profile && policy(@request_record).document?
    # Advisory consistency checks on the applicant's data (as for an Employee
    # Add Request): reviewers in reviewer mode only.
    @verification_checks = (OrganizationAccess::RegistrationProfile.verification_checks(@profile, today: BusinessDay.current(context: current_user.business)) if @may_review_documents)
    # Q-F2 / audit L2: the limited availability signal is computed — and so
    # can be rendered — only for reviewers who may decide (approve or reject);
    # view-only reviewers never receive it in any representation.
    @may_decide = policy(@request_record).approve? || policy(@request_record).reject?
    @identifier_available = (OrganizationAccess::Identity::RegistrationReview.identifier_available?(@request_record) if @may_decide && @request_record.open?)
  end

  def approve
    request_record = find_request(:approve?)
    result = OrganizationAccess::Identity::RegistrationReview.new.approve(
      actor: current_user, request_id: request_record.id, activation_url: OrganizationAccess::Identity::PublicUrls.activation_url,
      hire_date: params[:hire_date].presence
    )
    if result.ok?
      redirect_to employee_data_requests_join_request_path(request_record), notice: t("registration.review.approved")
    elsif result.error == :invalid && result.record.present?
      redirect_to employee_data_requests_join_request_path(request_record),
                  alert: t("registration.review.errors.employee_invalid", errors: Array(result.record).to_sentence)
    else
      redirect_to employee_data_requests_join_request_path(request_record), alert: t("registration.review.errors.#{result.error}")
    end
  end

  def reject
    request_record = find_request(:reject?)
    result = OrganizationAccess::Identity::RegistrationReview.new.reject(
      actor: current_user, request_id: request_record.id, note: params[:decision_note]
    )
    if result.ok?
      redirect_to employee_data_requests_path, notice: t("registration.review.rejected")
    else
      redirect_to employee_data_requests_join_request_path(request_record), alert: t("registration.review.errors.#{result.error}")
    end
  end

  # A directory applicant's ID photo (side=front|back): authorized, never cached.
  def document
    request_record = find_request(:document?)
    attachment = case params[:side]
    when "front" then request_record.profile&.id_front
    when "back"  then request_record.profile&.id_back
    end
    raise ActiveRecord::RecordNotFound unless attachment&.attached?

    response.headers["Cache-Control"]          = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_blob_stream attachment.blob, disposition: :inline
  end

  private

  def find_request(action)
    policy_scope(RegistrationRequest).find(params[:id]).tap { authorize _1, action }
  end

  def reject_data_formats
    head :not_acceptable if request.format.json? || request.format.xml?
  end
end
