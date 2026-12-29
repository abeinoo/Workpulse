# "Accept Employee Join Requests" (2026-12-28): whether employees may find this
# business in the 3asb directory and send it a join request. The owner, or an
# administrator RegistrationRequestPolicy#manage_intake? allows. The change is
# made by the audited OrganizationAccess::JoinRequestIntakeSetting, which
# re-checks the actor under the business row lock.
class Admin::JoinRequestSettingsController < ApplicationController
  before_action :authenticate_user!
  before_action -> { authorize RegistrationRequest, :manage_intake? }

  def update
    result = OrganizationAccess::JoinRequestIntakeSetting.call(
      business_id: current_user.business_id, actor: current_user, accepting: params.dig(:join_request_setting, :accepting)
    )
    if result.ok? || result.error == :unchanged
      redirect_to return_path, notice: t(result.record.accepts_join_requests? ? "join_request_settings.saved_on" : "join_request_settings.saved_off")
    else
      redirect_to return_path, alert: t("join_request_settings.failed")
    end
  end

  private

  # Back to the page the card was on: Settings (only for those who may open
  # it) or the registration link page.
  def return_path
    return admin_settings_path if params[:return_to] != "registration_link" && current_user.can?(:manage_settings)

    admin_registration_link_path
  end
end
