class Admin::BiometricDevicesController < Admin::BaseController
  before_action :set_device, only: [ :show, :edit, :update, :destroy, :regenerate_token ]
  before_action :set_branches, only: [ :new, :create, :edit, :update ]

  def index
    authorize BiometricDevice
    @devices = current_user.business.biometric_devices.includes(:branch).order(:name)
    @unassigned_count = @devices.count { |device| device.branch_id.nil? }
  end

  def show
    authorize @device
  end

  def new
    @device = current_user.business.biometric_devices.build
    authorize @device
  end

  def create
    @device = current_user.business.biometric_devices.build(device_params)
    authorize @device
    if @device.save
      show_issued_token(t("flash.biometric_device_created"))
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    authorize @device
  end

  def update
    authorize @device
    if @device.update(device_params)
      redirect_to admin_biometric_device_path(@device), notice: t("flash.biometric_device_updated")
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    authorize @device
    @device.destroy
    redirect_to admin_biometric_devices_path, notice: t("flash.biometric_device_deleted")
  end

  def regenerate_token
    authorize @device
    @device.regenerate_token!
    show_issued_token(t("flash.token_regenerated"))
  end

  private

  # The new token is shown once, on this response only: rendered (not
  # redirected — a redirect would have to re-read it or carry it in the flash
  # cookie) and never cached. The device page shows no token afterwards.
  def show_issued_token(notice)
    response.headers["Cache-Control"] = "no-store"
    flash.now[:notice] = notice
    render :show, status: :ok
  end

  def set_device
    @device = current_user.business.biometric_devices.find(params[:id])
  end

  # Active branches only; a device's current branch stays listed after it is
  # deactivated, so saving the form never silently unassigns the device. The
  # model refuses another business's branch or a newly chosen inactive one.
  def set_branches
    branches  = current_user.business.branches
    @branches = branches.active.or(branches.where(id: @device&.branch_id)).order(:name)
  end

  def device_params
    params.require(:biometric_device).permit(:name, :location_note, :branch_id, :active)
  end
end
