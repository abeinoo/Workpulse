# Anonymous self-registration through a business link / QR (OTP §9.5; D3, D7).
# The link token is exchanged for the session on the first GET and the browser
# is redirected to the clean /join URL (the token never stays in the address
# bar, history or a Referer — Referrer-Policy: no-referrer on every response).
# The business comes only from the link. The final answer is always "submitted".
class Users::RegistrationRequestsController < Users::OtpFlowController
  LINK_KEY      = :registration_link_id
  CHALLENGE_KEY = :registration_challenge

  rate_limit to: 5, within: 15.minutes, only: :create, name: "registration-request-identifier",
             by: :identifier_rate_limit_key, with: -> { render_form_with(t("otp.errors.rate_limited"), :too_many_requests) },
             store: Api::RateLimitStore
  # Volumetric ceiling only; a shared branch IP is governed by the CAPTCHA gate (M7).
  rate_limit to: OrganizationAccess::Identity::Flags.ip_requests_per_hour, within: 1.hour, only: :create,
             name: "registration-request-ip",
             with: -> { render_form_with(t("otp.errors.rate_limited"), :too_many_requests) }, store: Api::RateLimitStore
  rate_limit to: 30, within: 15.minutes, only: %i[confirm resend], name: "registration-request-steps-ip",
             with: -> { redirect_to join_path, alert: t("otp.errors.rate_limited") }, store: Api::RateLimitStore

  def show
    if params.key?(:registration_token)
      link = BusinessRegistrationLink.resolve(params[:registration_token])
      reset_registration_session
      session[LINK_KEY] = link.id if link
      return redirect_to(join_path)
    end

    @link = current_link
    return render(:invalid_link, status: :not_found) if @link.nil?
    return render(:unavailable) unless OrganizationAccess::Identity::RegistrationSubmission.available?(@link.business)

    @form = {}
  end

  def create
    @link = current_link
    return render(:invalid_link, status: :not_found) if @link.nil?
    return render_form_with(t("otp.errors.captcha_required"), :too_many_requests) unless captcha_allowed?

    result = submission.start(link: @link, first_name: params[:first_name], last_name: params[:last_name],
                              identifier: params[:identifier], channel: params[:channel], locale: I18n.locale)
    if result.ok?
      session[CHALLENGE_KEY] = { "public_id" => result.record.public_id,
                                 "first_name" => params[:first_name].to_s.strip, "last_name" => params[:last_name].to_s.strip }
      redirect_to verify_join_path, notice: t("otp.code_sent", hint: result.record.destination_hint)
    else
      render_form_with(t("registration.errors.#{result.error}", default: otp_error_message(result)), :unprocessable_content)
    end
  end

  def verify
    @handle = current_handle
    redirect_to join_path if @handle.nil? || current_link.nil?
  end

  def resend
    result = submission.resend(public_id: challenge["public_id"], channel: params[:channel].presence)
    if result.ok?
      redirect_to verify_join_path, notice: t("otp.code_resent", hint: result.record.destination_hint)
    else
      redirect_to verify_join_path, alert: otp_error_message(result)
    end
  end

  def confirm
    link = current_link
    return render(:invalid_link, status: :not_found) if link.nil?

    result = submission.verify(link: link, public_id: challenge["public_id"], otp_code: params[:otp_code],
                               first_name: challenge["first_name"], last_name: challenge["last_name"],
                               ip_address: request.remote_ip)
    if result.ok?
      reset_registration_session
      redirect_to join_submitted_path
    elsif %i[locked not_found link_invalid].include?(result.error)
      session.delete(CHALLENGE_KEY)
      redirect_to join_path, alert: otp_error_message(result)
    else
      @handle = current_handle
      flash.now[:alert] = otp_error_message(result)
      render :verify, status: :unprocessable_content
    end
  end

  def submitted; end

  private

  def submission = OrganizationAccess::Identity::RegistrationSubmission.new

  def current_link
    id = session[LINK_KEY]
    id && BusinessRegistrationLink.active.find_by(id: id)
  end

  def challenge = session[CHALLENGE_KEY].is_a?(Hash) ? session[CHALLENGE_KEY] : {}

  def current_handle
    public_id = challenge["public_id"]
    public_id.present? ? Verification.handle(public_id: public_id, purpose: OrganizationAccess::Identity::RegistrationSubmission::PURPOSE) : nil
  end

  def reset_registration_session
    session.delete(LINK_KEY)
    session.delete(CHALLENGE_KEY)
  end

  def render_form_with(message, status)
    @link ||= current_link
    return render(:invalid_link, status: :not_found) if @link.nil?

    @form = params.permit(:first_name, :last_name, :identifier).to_h
    flash.now[:alert] = message
    render :show, status: status
  end
end
