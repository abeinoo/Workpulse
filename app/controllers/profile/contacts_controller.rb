# Employee self-service view of their login contacts and their trust state
# (OTP TQ-1), with one-time-code verification of a stored contact (§9.3).
# The challenge's public id lives in the encrypted session only.
class Profile::ContactsController < ApplicationController
  before_action :authenticate_user!

  SESSION_KEY = :otp_contact_verification

  rate_limit to: 10, within: 1.hour, only: %i[start resend], name: "contact-verification-start",
             by: -> { current_user.id }, with: -> { redirect_with_alert(:rate_limited) }, store: Api::RateLimitStore
  rate_limit to: 20, within: 1.hour, only: :confirm, name: "contact-verification-confirm",
             by: -> { current_user.id }, with: -> { redirect_with_alert(:rate_limited) }, store: Api::RateLimitStore

  def show
    @user = current_user
    @verification_enabled = OrganizationAccess::Identity::Flags.enabled?(:contact_verification, business: @user.business)
    @change_enabled = OrganizationAccess::Identity::Flags.enabled?(:contact_change, business: @user.business)
  end

  def start
    result = OrganizationAccess::Identity::ContactVerification.start(
      user: current_user, kind: params[:kind], channel: params[:channel], locale: I18n.locale
    )
    if result.ok?
      session[SESSION_KEY] = result.record.public_id
      redirect_to verify_profile_contacts_path, notice: t("otp.code_sent", hint: result.record.destination_hint)
    else
      redirect_with_alert(result.error)
    end
  end

  def verify
    @handle = current_handle
    redirect_to profile_contacts_path if @handle.nil?
  end

  def confirm
    result = OrganizationAccess::Identity::ContactVerification.confirm(
      user: current_user, public_id: session[SESSION_KEY], otp_code: params[:otp_code]
    )
    if result.ok?
      session.delete(SESSION_KEY)
      redirect_to profile_contacts_path, notice: t("profile.contacts.verified.#{result.record}")
    elsif %i[locked expired not_found].include?(result.error)
      session.delete(SESSION_KEY) if result.error != :expired
      redirect_with_alert(result.error, to: result.error == :expired ? verify_profile_contacts_path : profile_contacts_path)
    else
      @handle = current_handle
      flash.now[:alert] = t("otp.errors.#{result.error}", default: t("otp.errors.invalid"))
      render :verify, status: :unprocessable_content
    end
  end

  def resend
    result = OrganizationAccess::Identity::ContactVerification.resend(
      user: current_user, public_id: session[SESSION_KEY], channel: params[:channel].presence
    )
    if result.ok?
      redirect_to verify_profile_contacts_path, notice: t("otp.code_resent", hint: result.record.destination_hint)
    else
      message = t("otp.errors.#{result.error}", seconds: result.retry_after, default: t("otp.errors.invalid"))
      redirect_to verify_profile_contacts_path, alert: message
    end
  end

  private

  def current_handle
    public_id = session[SESSION_KEY]
    return nil if public_id.blank?
    return nil unless Verification.issued_to?(public_id: public_id, purpose: "contact_verification", subject: current_user)

    Verification.handle(public_id: public_id, purpose: "contact_verification")
  end

  def redirect_with_alert(error, to: profile_contacts_path)
    redirect_to to, alert: t("otp.errors.#{error}", default: t("otp.errors.invalid"))
  end
end
