class Laundry::BaseController < ApplicationController
  before_action :authenticate_user!
  before_action :require_laundry_access!

  private

  # Any laundry permission (operational OR cost-reporting) grants entry to the
  # module; individual actions are still gated by their own, more specific
  # Pundit policies/checks — this only keeps out users with no laundry access
  # at all (e.g. an accountant with only laundry_cost_reports must still get
  # past this gate to reach the cost report controllers).
  LAUNDRY_PERMISSIONS = (OrganizationAccess::PermissionCatalog.group(:laundry_operations) +
                         OrganizationAccess::PermissionCatalog.group(:laundry_cost_reports)).map(&:to_sym).freeze

  def require_laundry_access!
    return if LAUNDRY_PERMISSIONS.any? { |p| current_user.can?(p) }

    redirect_to root_path, alert: t("flash.not_authorized")
  end

  # Active branches the current user may attribute towel activity to — the
  # branch scope of `permissions` (an ordered, most-specific-first list; the
  # first one held decides, with its own scope — OrganizationAccess::BranchAccess),
  # :view_towel_balances by default. Shift-assigned laundry staff get their
  # branch through the Current Shift Branch scope.
  def assignable_branches(*permissions)
    permissions = [ :view_towel_balances ] if permissions.empty?
    grant    = current_user.branch_access(*permissions)
    branches = current_user.business.branches.active.order(:name)
    grant.all? ? branches : branches.where(id: grant.branch_ids)
  end
  helper_method :assignable_branches

  def laundry_towel_types
    current_user.business.towel_types.active.order(:name)
  end
  helper_method :laundry_towel_types
end
