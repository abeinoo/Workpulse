# Send Activation Invite (OTP D5): an administrator who may edit the employee
# sends the activation-page link to one of the employee's stored contacts.
class Admin::ActivationInvitesController < Admin::BaseController
  rate_limit to: 30, within: 1.hour, only: :create, name: "activation-invite",
             by: -> { current_user.id }, with: -> { redirect_back_or_to admin_users_path, alert: t("otp.errors.rate_limited") },
             store: Api::RateLimitStore

  def create
    user = policy_scope(User).find(params[:user_id])
    authorize user, :update?

    result = OrganizationAccess::Identity::ActivationInvite.new.call(
      actor: current_user, user_id: user.id, kind: params[:kind], channel: params[:channel],
      activation_url: OrganizationAccess::Identity::PublicUrls.activation_url
    )
    if result.ok?
      redirect_to admin_user_path(user), notice: t("otp.invite.sent")
    else
      redirect_to admin_user_path(user), alert: t("otp.invite.errors.#{result.error}")
    end
  end
end
