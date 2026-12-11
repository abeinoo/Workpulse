# First-time activation with a one-time code (OTP §9.1). Every answer before the
# code is verified is the same whether or not an eligible account exists.
class Users::ActivationsController < Users::OtpFlowController
  CHALLENGE_KEY = :otp_activation_challenge
  GRANT_KEY     = :otp_activation_grant

  rate_limit to: 5, within: 15.minutes, only: :create, name: "activation-identifier",
             by: :identifier_rate_limit_key, with: -> { render_new_with(t("otp.errors.rate_limited"), :too_many_requests) },
             store: Api::RateLimitStore
  # Volumetric ceiling only; a shared branch IP is governed by the CAPTCHA gate (M7).
  rate_limit to: OrganizationAccess::Identity::Flags.ip_requests_per_hour, within: 1.hour, only: :create,
             name: "activation-ip", with: -> { render_new_with(t("otp.errors.rate_limited"), :too_many_requests) },
             store: Api::RateLimitStore
  rate_limit to: 30, within: 15.minutes, only: %i[confirm resend complete], name: "activation-steps-ip",
             with: -> { redirect_to new_users_activation_path, alert: t("otp.errors.rate_limited") }, store: Api::RateLimitStore

  def new
    @identifier = ""
  end

  def create
    return render_new_with(t("otp.errors.captcha_required"), :too_many_requests) unless captcha_allowed?

    result = flow.start(identifier: params[:identifier], channel: params[:channel], locale: I18n.locale)
    if result.ok?
      reset_flow_session
      session[CHALLENGE_KEY] = result.record.public_id
      redirect_to verify_users_activation_path, notice: t("otp.code_sent_generic")
    else
      render_new_with(otp_error_message(result), :unprocessable_content)
    end
  end

  def verify
    @handle = current_handle
    redirect_to new_users_activation_path if @handle.nil?
  end

  def resend
    result = flow.resend(public_id: session[CHALLENGE_KEY], channel: params[:channel].presence)
    flash_key = result.ok? ? :notice : :alert
    redirect_to verify_users_activation_path, flash_key => (result.ok? ? t("otp.code_resent_generic") : otp_error_message(result))
  end

  def confirm
    result = flow.verify(public_id: session[CHALLENGE_KEY], otp_code: params[:otp_code])
    if result.ok?
      session.delete(CHALLENGE_KEY)
      session[GRANT_KEY] = result.record
      redirect_to password_users_activation_path
    elsif %i[locked not_found].include?(result.error)
      reset_flow_session
      redirect_to new_users_activation_path, alert: otp_error_message(result)
    else
      @handle = current_handle
      flash.now[:alert] = otp_error_message(result)
      render :verify, status: :unprocessable_content
    end
  end

  def password
    redirect_to new_users_activation_path if session[GRANT_KEY].blank?
  end

  def complete
    result = flow.complete(grant: session[GRANT_KEY], password: params[:password],
                           password_confirmation: params[:password_confirmation], ip_address: request.remote_ip)
    if result.ok?
      reset_flow_session
      sign_in(result.record) # D9: activation signs the employee in
      redirect_to after_sign_in_path_for(result.record), notice: t("otp.activation.completed")
    elsif result.error == :password_invalid
      @password_errors = result.record
      render :password, status: :unprocessable_content
    else
      reset_flow_session
      redirect_to new_users_activation_path, alert: t("otp.activation.grant_invalid")
    end
  end

  private

  def flow = OrganizationAccess::Identity::ActivationFlow.new

  def current_handle
    public_id = session[CHALLENGE_KEY]
    public_id.present? ? Verification.handle(public_id: public_id, purpose: OrganizationAccess::Identity::ActivationFlow::PURPOSE) : nil
  end

  def reset_flow_session
    session.delete(CHALLENGE_KEY)
    session.delete(GRANT_KEY)
  end

  def render_new_with(message, status)
    @identifier = params[:identifier].to_s
    flash.now[:alert] = message
    render :new, status: status
  end
end
