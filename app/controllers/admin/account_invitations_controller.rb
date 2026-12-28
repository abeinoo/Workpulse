# Account invitations for an existing, pending employee (owner-approved
# 2026-12-27; docs/architecture/account_invitations.md).
#
#   POST   /admin/users/:user_id/account_invitation — issue a new link (supersedes
#          the open one) and show it ONCE on this response, with a copy button
#          (the page also tries to copy it at once) and a WhatsApp message the
#          administrator sends by hand; when it replaced a link, the page says
#          the previous one no longer works (a link is never shown again, so
#          "Generate a new link & Copy" is the way to get a copyable link);
#   DELETE /admin/users/:user_id/account_invitation — revoke the open link.
#
# The link is never stored, flashed, logged or put in a redirect: the page is
# rendered directly, never cached and sends no referrer.
class Admin::AccountInvitationsController < Admin::BaseController
  rate_limit to: 30, within: 1.hour, only: :create, name: "account-invitation",
             by: -> { current_user.id }, with: -> { redirect_back_or_to admin_users_path, alert: t("otp.errors.rate_limited") },
             store: Api::RateLimitStore

  after_action -> { response.headers["Cache-Control"] = "no-store"; response.headers["Referrer-Policy"] = "no-referrer" }

  def create
    @user = policy_scope(User).find(params[:user_id])
    authorize @user, :invite?

    result = OrganizationAccess::Identity::AccountInvitations.new.issue!(actor: current_user, user_id: @user.id)
    return redirect_to(admin_user_path(@user), alert: t("account_invitations.admin.errors.#{result.error}")) unless result.ok?

    @invitation = result.record.invitation
    @replaced_previous = result.record.replaced_count.positive?
    @link = OrganizationAccess::Identity::PublicUrls.invitation_url(result.record.token)
    @share = AccountInvitationsHelper::Share.for(user: @user, link: @link)
    render :create
  end

  def destroy
    @user = policy_scope(User).find(params[:user_id])
    authorize @user, :revoke_invitation?

    result = OrganizationAccess::Identity::AccountInvitations.new.revoke!(actor: current_user, user_id: @user.id)
    if result.ok?
      redirect_to admin_user_path(@user), notice: t("account_invitations.admin.revoked")
    else
      redirect_to admin_user_path(@user), alert: t("account_invitations.admin.errors.#{result.error}")
    end
  end
end
