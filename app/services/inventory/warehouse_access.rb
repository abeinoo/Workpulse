module Inventory
  # Inventory & Purchasing implementation of the Organization & Access
  # OrganizationAccess::WarehouseAccessProvider contract (registered in
  # config/initializers/organization_access_warehouse_access_provider.rb):
  # the warehouses ONE explicit warehouse scope of a user's role allows for ONE
  # inventory permission — the only source of inventory warehouse access
  # (approved 2026-11-27). User#inventory_warehouse_ids decides when to ask
  # (only for a permission the user holds, with a configured scope; owners
  # never get here).
  #
  #   branch_warehouse     the kind "branch" warehouse of the branch the user
  #       works at on today's business day (User#effective_branch_on with
  #       BusinessDay.current). That branch must be an ACTIVE SALES branch of
  #       their business. No shift, another business's / inactive / non-sales
  #       branch, or no branch warehouse -> []. Never a managed branch.
  #   selected_warehouses  the role's permission_role_warehouse_scopes rows for
  #       that permission, operational warehouses of the business only; none -> []
  #   anything else        []
  #
  # Always an Array: there is no "every warehouse" answer here.
  module WarehouseAccess
    module_function

    def scoped_warehouse_ids_for(user, permission:, scope:)
      business_id = user.business_id
      return [] if business_id.nil?

      own = Warehouse.where(business_id: business_id).operational
      case scope.to_s
      when "branch_warehouse"
        branch = todays_branch_for(user)
        return [] unless branch && branch.business_id == business_id && branch.active? && branch.branch_type_sales?

        own.where(kind: "branch", branch_id: branch.id).order(:id).pluck(:id)
      when "selected_warehouses"
        role_id = user.permission_role_id
        return [] if role_id.nil?

        selected = PermissionRoleWarehouseScope.where(business_id: business_id, permission_role_id: role_id,
                                                      permission: permission.to_s)
        own.where(id: selected.select(:warehouse_id)).order(:id).pluck(:id)
      else
        []
      end
    end

    # The branch a branch_warehouse scope resolves to for `user` today: their
    # shift assignment on the current business day, or nil. The one
    # definition; the resolver above checks the branch is eligible.
    def todays_branch_for(user)
      business = user&.business
      return nil if business.nil?

      user.effective_branch_on(BusinessDay.current(context: business))
    end
  end
end
