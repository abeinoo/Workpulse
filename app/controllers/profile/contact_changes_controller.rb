# Self-service change of the signed-in user's phone number or email (OTP §9.4;
# D12). The challenge's public id lives in the encrypted session only.
class Profile::ContactChangesController < ApplicationController
  before_action :authenticate_user!

  SESSION_KEY = :otp_contact_change

  rate_limit to: 5, within: 1.hour, only: %i[create resend], name: "contact-change-start",
             by: -> { current_user.id }, with: -> { redirect_to profile_contacts_path, alert: t("otp.errors.rate_limited") },
             store: Api::RateLimitStore
  rate_limit to: 20, within: 1.hour, only: :confirm, name: "contact-change-confirm",
             by: -> { current_user.id }, with: -> { redirect_to profile_contacts_path, alert: t("otp.errors.rate_limited") },
             store: Api::RateLimitStore

  def new
    @kind = User::CONTACT_KINDS.include?(params[:kind]) ? params[:kind] : "phone_number"
    return redirect_to(profile_contacts_path, alert: t("otp.errors.unavailable")) unless flow_enabled?
  end

  def create
    result = service.start(user: current_user, kind: params[:kind], new_value: params[:new_value],
                           current_password: params[:current_password], channel: params[:channel], locale: I18n.locale)
    if result.ok?
      session[SESSION_KEY] = result.record.public_id
      redirect_to verify_profile_contact_change_path, notice: t("otp.code_sent", hint: result.record.destination_hint)
    else
      @kind = User::CONTACT_KINDS.include?(params[:kind]) ? params[:kind] : "phone_number"
      @new_value = params[:new_value].to_s
      flash.now[:alert] = t("profile.contact_change.errors.#{result.error}", default: t("otp.errors.#{result.error}", default: t("otp.errors.invalid")))
      render :new, status: :unprocessable_content
    end
  end

  def verify
    @handle = current_handle
    redirect_to profile_contacts_path if @handle.nil?
  end

  def resend
    result = service.resend(user: current_user, public_id: session[SESSION_KEY], channel: params[:channel].presence)
    if result.ok?
      redirect_to verify_profile_contact_change_path, notice: t("otp.code_resent", hint: result.record.destination_hint)
    else
      redirect_to verify_profile_contact_change_path,
                  alert: t("otp.errors.#{result.error}", seconds: result.retry_after, default: t("otp.errors.invalid"))
    end
  end

  def confirm
    result = service.confirm(user: current_user, public_id: session[SESSION_KEY], otp_code: params[:otp_code])
    if result.ok?
      session.delete(SESSION_KEY)
      redirect_to profile_contacts_path, notice: t("profile.contact_change.changed.#{result.record}")
    elsif %i[locked not_found change_refused].include?(result.error)
      session.delete(SESSION_KEY)
      redirect_to profile_contacts_path,
                  alert: t("profile.contact_change.errors.#{result.error}", default: t("otp.errors.#{result.error}"))
    else
      @handle = current_handle
      flash.now[:alert] = t("otp.errors.#{result.error}", default: t("otp.errors.invalid"))
      render :verify, status: :unprocessable_content
    end
  end

  private

  def service = OrganizationAccess::Identity::ContactChange.new

  def flow_enabled? = OrganizationAccess::Identity::Flags.enabled?(:contact_change, business: current_user.business)

  def current_handle
    public_id = session[SESSION_KEY]
    return nil if public_id.blank?
    return nil unless Verification.issued_to?(public_id: public_id, purpose: "contact_change", subject: current_user)

    Verification.handle(public_id: public_id, purpose: "contact_change")
  end
end
