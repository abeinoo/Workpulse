module Api
  module V1
    # Permission Roles (standard contract) — the Admin → Roles screens.
    #
    # Gate: manage_roles (PermissionRolePolicy); roles of the caller's business only.
    # Writes go through the role services the web screens use, unchanged:
    # OrganizationAccess::CreateRole / UpdateRole / DeleteRole (grant breadth —
    # nobody grants a permission, scope, branch or warehouse beyond their own —
    # and the audited scope saves) and ChangeUserRole (RoleAssignmentRule) for
    # assigning / removing members. `catalog` is the role editor's catalogue:
    # groups, dependencies, scope options, and what the caller may grant.
    class PermissionRolesController < BaseController
      standard_api_contract!

      def catalog
        authorize PermissionRole, :index?
        render_api_success({
          groups: PermissionRole::PERMISSION_GROUPS.map { |key, permissions| { key: key.to_s, permissions: permissions } },
          dependencies: PermissionRole::PERMISSION_DEPENDENCIES,
          branch_scopable_permissions: PermissionRole::SCOPABLE_PERMISSIONS,
          warehouse_scopable_permissions: PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS,
          optional_warehouse_scope_permissions: PermissionRole::OPTIONAL_WAREHOUSE_SCOPE_PERMISSIONS,
          scope_options: (PermissionRole::SCOPABLE_PERMISSIONS + PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS)
                           .uniq.index_with { PermissionRole.scope_options_for(_1) },
          role_types: PermissionRole::ROLE_TYPES,
          workspaces: PermissionRole.workspaces.keys,
          grantable_permissions: OrganizationAccess::PermissionGrants.grantable_permissions(current_user),
          all_branches_grantable: current_user.owner?,
          branch_options: OrganizationAccess::RoleBranchScopes.options_for(actor: current_user),
          warehouse_options: OrganizationAccess::RoleWarehouseScopes.options_for(actor: current_user)
        })
      end

      def index
        authorize PermissionRole
        roles = policy_scope(PermissionRole).ordered.to_a
        member_counts = User.where(permission_role_id: roles.map(&:id)).group(:permission_role_id).count
        render_api_success(roles.map { summary(_1, member_counts.fetch(_1.id, 0)) })
      end

      def show
        role = policy_scope(PermissionRole).find(params[:id])
        authorize role
        render_api_success(detail(role))
      end

      def create
        authorize PermissionRole
        result = OrganizationAccess::CreateRole.new(actor: current_user, attributes: role_params,
                                                    warehouse_scopes: warehouse_scope_params,
                                                    branch_scopes: branch_scope_params).call
        render_saved(result, status: :created)
      end

      def update
        role = policy_scope(PermissionRole).find(params[:id])
        authorize role
        result = OrganizationAccess::UpdateRole.new(role.id, actor: current_user, attributes: role_params,
                                                    warehouse_scopes: warehouse_scope_params(stored_for: role),
                                                    branch_scopes: branch_scope_params(stored_for: role)).call
        render_saved(result)
      end

      def destroy
        role = policy_scope(PermissionRole).find(params[:id])
        authorize role
        result = OrganizationAccess::DeleteRole.new(role.id, actor: current_user).call
        raise Pundit::NotAuthorizedError if result.error == :not_authorized
        return render_api_error(:conflict, message: I18n.t("flash.permission_role_has_users")) unless result.ok?

        render_api_success({ id: role.id, deleted: true })
      end

      def assign_user
        change_member(role_id_after: ->(role) { role.id })
      end

      def remove_user
        change_member(role_id_after: ->(_role) { nil })
      end

      private

      def change_member(role_id_after:)
        role = policy_scope(PermissionRole).find(params[:id])
        authorize role, :update?
        result = OrganizationAccess::ChangeUserRole.new(params.require(:user_id), actor: current_user,
                                                        role_id: role_id_after.call(role)).call
        raise Pundit::NotAuthorizedError unless result.ok?

        render_api_success({ user: { id: result.record.id, full_name: result.record.full_name,
                                     permission_role_id: result.record.permission_role_id } })
      end

      def render_saved(result, status: :ok)
        raise Pundit::NotAuthorizedError if result.error == :not_authorized
        return render_api_success(detail(result.record.reload), status: status) if result.ok?
        return render_validation_errors(result.record) if result.record.errors.any?

        render_api_error(:business_rule_violation, message: I18n.t("api.errors.validation_failed"))
      end

      def summary(role, member_count)
        {
          id: role.id, name: role.name, description: role.description, role_type: role.role_type,
          workspace: role.workspace, permissions_count: role.permissions.size, member_count: member_count,
          updated_at: role.updated_at.iso8601
        }
      end

      def detail(role)
        members = role.users.order(:first_name, :last_name).to_a
        summary(role, members.size).merge(
          permissions: role.permissions,
          permission_scopes: role.permission_scopes || {},
          branch_scopes: OrganizationAccess::RoleBranchScopes.selections_for(role: role),
          warehouse_scopes: OrganizationAccess::RoleWarehouseScopes.selections_for(role: role),
          manageable: policy(role).update?,
          members: members.map { { id: _1.id, full_name: _1.full_name } }
        )
      end

      def role_params
        params.require(:permission_role)
              .permit(:name, :description, :role_type, :workspace, permissions: [], permission_scopes: {})
      end

      # { permission => [branch_id] } for permissions whose scope is selected_branches.
      # The role services replace the stored lists with exactly what is passed (the
      # web form always sends them all), so on update an omitted `branch_scopes`
      # keeps the stored lists instead of emptying them.
      def branch_scope_params(stored_for: nil)
        nested_scope_params(:branch_scopes, PermissionRole::SCOPABLE_PERMISSIONS) do
          stored_for ? OrganizationAccess::RoleBranchScopes.selections_for(role: stored_for) : {}
        end
      end

      # { permission => [warehouse_id] } for permissions whose scope is selected_warehouses
      # (omitted on update: the stored lists are kept, as above).
      def warehouse_scope_params(stored_for: nil)
        nested_scope_params(:warehouse_scopes, PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS) do
          stored_for ? OrganizationAccess::RoleWarehouseScopes.selections_for(role: stored_for) : {}
        end
      end

      def nested_scope_params(key, permissions)
        raw = params[:permission_role]
        return yield unless raw.is_a?(ActionController::Parameters) && raw.key?(key)

        raw.permit(key => permissions.index_with { [] })[key]&.to_h || {}
      end
    end
  end
end
