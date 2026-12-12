# The business's self-registration link and QR code (OTP D3, TQ-7): show,
# rotate (revokes the current one), revoke. Responses are not cached.
class Admin::RegistrationLinksController < ApplicationController
  before_action :authenticate_user!
  before_action -> { authorize RegistrationRequest, :manage_links? }
  after_action  -> { response.headers["Cache-Control"] = "no-store" }

  def show
    @link = OrganizationAccess::Identity::RegistrationLinks.active_for(current_user.business)
    @available = OrganizationAccess::Identity::RegistrationSubmission.available?(current_user.business)
    return unless @link

    @url = OrganizationAccess::Identity::PublicUrls.join_url(@link.token)
    @qr_data_url = RQRCode::QRCode.new(@url).as_png(size: 480, border_modules: 2).to_data_url
  end

  def rotate
    result = OrganizationAccess::Identity::RegistrationLinks.new.rotate!(actor: current_user)
    if result.ok?
      redirect_to admin_registration_link_path, notice: t("registration.links.rotated")
    else
      redirect_to admin_registration_link_path, alert: t("registration.links.#{result.error}")
    end
  end

  def revoke
    result = OrganizationAccess::Identity::RegistrationLinks.new.revoke!(actor: current_user)
    redirect_to admin_registration_link_path,
                (result.ok? ? :notice : :alert) => t(result.ok? ? "registration.links.revoked" : "registration.links.none")
  end
end
