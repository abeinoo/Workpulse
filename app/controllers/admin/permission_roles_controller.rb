class Admin::PermissionRolesController < Admin::BaseController
  # Allow users with manage_roles permission in addition to super_admin.
  skip_before_action :require_admin_access!
  before_action :require_roles_management_access!
  before_action :set_permission_role, only: [ :show, :edit, :update, :destroy, :assign_user, :remove_user ]

  def index
    @permission_roles = policy_scope(PermissionRole)
                          .includes(:users)
                          .ordered
  end

  def show
    authorize @permission_role
    @users = @permission_role.users.includes(profile_photo_attachment: :blob).order(:first_name, :last_name)
    @available_users = current_user.business.users
                                   .where(permission_role_id: [ nil, @permission_role.id ])
                                   .where.not(id: current_user.business.owner_id)
                                   .order(:first_name, :last_name)
    @warehouse_scope_selections = OrganizationAccess::RoleWarehouseScopes.selections_for(role: @permission_role)
    @branch_scope_selections    = OrganizationAccess::RoleBranchScopes.selections_for(role: @permission_role)
    @branch_scope_names         = current_user.business.branches.where(id: @branch_scope_selections.values.flatten)
                                              .pluck(:id, :name).to_h
    # Names only of warehouses the viewer reaches themselves.
    @warehouse_scope_names = if @warehouse_scope_selections.any?
                               OrganizationAccess::RoleWarehouseScopes.options_for(actor: current_user).to_h { [ _1[:id], _1[:name] ] }
    else
                               {}
    end
  end

  def new
    @permission_role = current_user.business.permission_roles.new
    authorize @permission_role
    load_warehouse_scope_form
  end

  def create
    authorize PermissionRole

    result = OrganizationAccess::CreateRole.new(actor: current_user, attributes: permission_role_params,
                                                warehouse_scopes: warehouse_scope_params,
                                                branch_scopes: branch_scope_params).call
    raise Pundit::NotAuthorizedError if result.error == :not_authorized

    @permission_role = result.record

    if result.ok?
      redirect_to admin_permission_role_path(@permission_role),
                  notice: t("flash.permission_role_created")
    else
      load_warehouse_scope_form(submitted: warehouse_scope_params, submitted_branches: branch_scope_params)
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    authorize @permission_role
    load_warehouse_scope_form
  end

  def update
    authorize @permission_role

    result = OrganizationAccess::UpdateRole.new(@permission_role.id, actor: current_user,
                                                attributes: permission_role_params,
                                                warehouse_scopes: warehouse_scope_params,
                                                branch_scopes: branch_scope_params).call
    raise Pundit::NotAuthorizedError if result.error == :not_authorized

    @permission_role = result.record

    if result.ok?
      redirect_to admin_permission_role_path(@permission_role),
                  notice: t("flash.permission_role_updated")
    else
      load_warehouse_scope_form(submitted: warehouse_scope_params, submitted_branches: branch_scope_params)
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    authorize @permission_role

    result = OrganizationAccess::DeleteRole.new(@permission_role.id, actor: current_user).call
    raise Pundit::NotAuthorizedError if result.error == :not_authorized

    if result.ok?
      redirect_to admin_permission_roles_path,
                  notice: t("flash.permission_role_deleted")
    else
      redirect_to admin_permission_roles_path,
                  alert: t("flash.permission_role_has_users")
    end
  end

  def assign_user
    authorize @permission_role, :update?

    result = OrganizationAccess::ChangeUserRole.new(params[:user_id], actor: current_user,
                                                    role_id: @permission_role.id).call
    return redirect_to admin_permission_role_path(@permission_role), alert: t("flash.not_authorized") unless result.ok?

    redirect_to admin_permission_role_path(@permission_role),
                notice: t("flash.permission_role_user_assigned", name: result.record.full_name)
  end

  def remove_user
    authorize @permission_role, :update?

    result = OrganizationAccess::ChangeUserRole.new(params[:user_id], actor: current_user, role_id: nil).call
    return redirect_to admin_permission_role_path(@permission_role), alert: t("flash.not_authorized") unless result.ok?

    redirect_to admin_permission_role_path(@permission_role),
                notice: t("flash.permission_role_user_removed", name: result.record.full_name)
  end

  private

  def set_permission_role
    @permission_role = current_user.business.permission_roles.find(params[:id])
  end

  def permission_role_params
    params.require(:permission_role)
          .permit(:name, :description, :role_type, :workspace, permissions: [], permission_scopes: {})
  end

  # The Selected Warehouses picker: the warehouses this editor may offer, and
  # the stored (or just submitted) selection of each permission.
  # Also the role AS SAVED, for Role Edit's Review changes / Discard (a refused
  # save re-renders the submitted values; the stored ones are read again).
  def load_warehouse_scope_form(submitted: nil, submitted_branches: nil)
    load_branch_scope_form(submitted: submitted_branches)
    stored = OrganizationAccess::RoleWarehouseScopes.selections_for(role: @permission_role)
    @warehouse_scope_options    = OrganizationAccess::RoleWarehouseScopes.options_for(actor: current_user)
    @warehouse_scope_selections = submitted || stored
    @saved_permission_role = if @permission_role.persisted?
                               submitted ? current_user.business.permission_roles.find(@permission_role.id) : @permission_role
    end
    @saved_warehouse_scope_selections = stored
  end

  # The Selected Branches lists (OrganizationAccess::RoleBranchScopes): the
  # branches this editor may offer per permission, and the stored (or just
  # submitted) selection of each permission.
  def load_branch_scope_form(submitted: nil)
    stored = OrganizationAccess::RoleBranchScopes.selections_for(role: @permission_role)
    @branch_scope_options    = OrganizationAccess::RoleBranchScopes.options_for(actor: current_user)
    @branch_scope_selections = submitted || stored
    @saved_branch_scope_selections = stored
  end

  # { permission => [branch_id] } — the Selected Branches lists of the branch
  # scopes; validated and saved by the role service (RoleBranchScopes).
  def branch_scope_params
    allowed = PermissionRole::SCOPABLE_PERMISSIONS.index_with { [] }
    permitted = params[:permission_role].is_a?(ActionController::Parameters) ? params[:permission_role].permit(branch_scopes: allowed) : {}
    permitted[:branch_scopes]&.to_h || {}
  end

  # { permission => [warehouse_id] } — the Selected Warehouses lists of the
  # inventory warehouse scopes; validated and saved by the role service.
  def warehouse_scope_params
    allowed = PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS.index_with { [] }
    permitted = params[:permission_role].is_a?(ActionController::Parameters) ? params[:permission_role].permit(warehouse_scopes: allowed) : {}
    permitted[:warehouse_scopes]&.to_h || {}
  end

  def require_roles_management_access!
    unless current_user.can?(:manage_roles)
      redirect_to root_path, alert: t("flash.not_authorized")
    end
  end
end
