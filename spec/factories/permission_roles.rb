FactoryBot.define do
  factory :permission_role do
    association :business
    sequence(:name) { |n| "Role #{n}" }
    description     { nil }
    permissions     { [] }

    # Every permission; every warehouse-scopable inventory permission gets an
    # explicit Selected Warehouses scope listing the business's operational
    # warehouses at creation (a warehouse created later is not reachable until
    # it is selected — as in the application).
    trait :full_access do
      name              { "Full Access" }
      permissions       { PermissionRole::ALL_PERMISSIONS }
      # Every branch-scopable permission: All Branches (2026-12-06 — a scope is required).
      permission_scopes do
        PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS.index_with { "selected_warehouses" }
          .merge(PermissionRole::SCOPABLE_PERMISSIONS.index_with { "all_branches" })
      end

      after(:create) do |role|
        Warehouse.where(business_id: role.business_id).operational.find_each do |warehouse|
          PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS.each do |permission|
            PermissionRoleWarehouseScope.create!(business_id: role.business_id, permission_role_id: role.id,
                                                 permission: permission, warehouse: warehouse)
          end
        end
      end
    end

    trait :view_only do
      name        { "View Only" }
      permissions { %w[view_employees view_attendance view_payroll view_requests view_shifts view_reports] }
    end

    trait :with_manage_roles do
      permissions { %w[manage_roles] }
    end
  end
end
