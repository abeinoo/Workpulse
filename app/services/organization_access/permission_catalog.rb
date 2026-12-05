module OrganizationAccess
  # Read-only Organization & Access boundary over the permission catalogue for
  # callers OUTSIDE the domain (PermissionRole pilot, Step 2 — see
  # docs/architecture/permission-role-migration-plan.md, interface I3).
  #
  # Delegates to PermissionRole::PERMISSION_GROUPS, which stays the single
  # source of truth: nothing is copied here. Step 3 will move the Laundry
  # workspace gate and EmployeeDataRequestPolicy#index? onto this interface.
  module PermissionCatalog
    module_function

    # The permission names (Strings) of a permission group — the very array
    # PermissionRole::PERMISSION_GROUPS holds (returned as-is, not copied).
    # Raises KeyError for an unknown group instead of returning nil.
    def group(name)
      PermissionRole::PERMISSION_GROUPS.fetch(name.to_sym)
    end


    # Whether an inventory permission takes a warehouse scope on the role
    # (PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS) — for Inventory's
    # permission_role_warehouse_scopes validation.
    def warehouse_scopable?(permission)
      PermissionRole.warehouse_scopable?(permission)
    end

    # The retired permissions (PermissionRole::RETIRED_PERMISSIONS): grant
    # nothing, never kept on a role — for Inventory, whose selection rows
    # for them are removed by the retired-permission cleanup.
    def retired_permissions
      PermissionRole::RETIRED_PERMISSIONS
    end

    # Every warehouse-scopable inventory permission, for Inventory's role
    # warehouse-scope picker.
    def warehouse_scopable_permissions = PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS
  end
end
