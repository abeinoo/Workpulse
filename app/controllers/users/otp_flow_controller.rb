# Base of the anonymous one-time-code pages (activation, password recovery):
# the challenge public id and the grant live only in the encrypted session,
# never in a URL; responses are not cached and send no referrer; the start
# action is behind the CAPTCHA gate (D10, TQ-10) and IP / identifier limits.
class Users::OtpFlowController < ApplicationController
  layout "application"

  before_action :redirect_signed_in_user
  after_action  :no_store_no_referrer

  private

  def redirect_signed_in_user
    redirect_to root_path if user_signed_in?
  end

  def no_store_no_referrer
    response.headers["Cache-Control"]  = "no-store"
    response.headers["Referrer-Policy"] = "no-referrer"
  end

  def captcha_allowed?
    OrganizationAccess::Identity::Captcha.allow?(ip: request.remote_ip, identifier: captcha_identifier,
                                                 captcha_token: params[:captcha_token])
  end

  def captcha_identifier = params[:identifier].to_s

  def otp_error_message(result)
    t("otp.errors.#{result.error}", seconds: result.retry_after, default: t("otp.errors.invalid"))
  end

  def identifier_rate_limit_key
    typed = params[:identifier].to_s.strip.downcase
    typed = PhoneNumber.comparison_key(typed) || typed unless typed.include?("@")
    "#{request.remote_ip}:#{Digest::SHA256.hexdigest(typed)}"
  end

  def channels_for_identifier(identifier)
    kind = OrganizationAccess::Identity::Destination.kind_of(identifier)
    OrganizationAccess::Identity::Flags.channels_for(kind)
  end
end
