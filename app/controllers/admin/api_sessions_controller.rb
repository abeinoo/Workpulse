# Administrative revocation of one API device session (decision T-4, audit M3).
# Authority: the existing UserPolicy#reset_password? rule — whoever may reset
# the employee's password may end their device sessions; no new permission.
# Business- and scope-bound through policy_scope(User); only the selected
# session of that employee is revoked; audited with the actor. Never shows a
# token or digest — sessions are addressed by their public id.
class Admin::ApiSessionsController < Admin::BaseController
  def destroy
    user = policy_scope(User).find(params[:user_id])
    authorize user, :reset_password?
    session = ApiSession.where(user_id: user.id).find_by!(public_id: params[:id])

    OrganizationAccess::ApiTokens::Revoker.revoke!(session: session, reason: :admin_revoked, actor: current_user)
    redirect_to admin_user_path(user), notice: t("api_sessions.admin.revoked")
  end
end
