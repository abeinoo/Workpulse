# Self-registration review (OTP §9.5; D4 — separate from Employee Data Requests,
# reusing its permission codes; TQ-3 all-branches rule; Q-F2 limited signal).
# Not under Admin::BaseController: reviewers may hold only onboarding
# permissions; RegistrationRequestPolicy decides.
class Admin::RegistrationRequestsController < ApplicationController
  include ActiveStorage::Streaming

  before_action :authenticate_user!

  def index
    authorize RegistrationRequest, :index?
    base = policy_scope(RegistrationRequest)
    @status_counts = base.group(:status).count
    @status = RegistrationRequest::STATUSES.include?(params[:status]) ? params[:status] : "pending_review"
    @requests = base.where(status: @status).order(created_at: :desc).limit(200)
  end

  def show
    @request_record = policy_scope(RegistrationRequest).includes(profile: [ { id_front_attachment: :blob },
                                                                             { id_back_attachment: :blob } ])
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
    request_record = policy_scope(RegistrationRequest).find(params[:id])
    authorize request_record, :approve?
    result = OrganizationAccess::Identity::RegistrationReview.new.approve(
      actor: current_user, request_id: request_record.id, activation_url: OrganizationAccess::Identity::PublicUrls.activation_url,
      hire_date: params[:hire_date].presence
    )
    if result.ok?
      redirect_to admin_registration_request_path(request_record), notice: t("registration.review.approved")
    elsif result.error == :invalid && result.record.present?
      redirect_to admin_registration_request_path(request_record),
                  alert: t("registration.review.errors.employee_invalid", errors: Array(result.record).to_sentence)
    else
      redirect_to admin_registration_request_path(request_record), alert: t("registration.review.errors.#{result.error}")
    end
  end

  def reject
    request_record = policy_scope(RegistrationRequest).find(params[:id])
    authorize request_record, :reject?
    result = OrganizationAccess::Identity::RegistrationReview.new.reject(
      actor: current_user, request_id: request_record.id, note: params[:decision_note]
    )
    if result.ok?
      redirect_to admin_registration_requests_path, notice: t("registration.review.rejected")
    else
      redirect_to admin_registration_request_path(request_record), alert: t("registration.review.errors.#{result.error}")
    end
  end

  def document
    request_record = policy_scope(RegistrationRequest).find(params[:id])
    authorize request_record, :document?
    profile = request_record.profile
    attachment = case params[:side]
    when "front" then profile&.id_front
    when "back"  then profile&.id_back
    end
    raise ActiveRecord::RecordNotFound unless attachment&.attached?

    response.headers["Cache-Control"]          = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_blob_stream attachment.blob, disposition: :inline
  end
end
