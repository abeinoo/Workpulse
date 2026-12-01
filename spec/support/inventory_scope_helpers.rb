# Test setup for inventory warehouse access, which comes ONLY from the
# explicit warehouse scope of each inventory permission on a role (approved
# 2026-11-27). Nothing here is implicit: every helper writes real scopes and
# real Selected Warehouses rows, exactly as Role Edit would.
module InventoryScopeHelpers
  # The held permissions these helpers scope implicitly: the MANDATORY ones.
  # An optional scope (PermissionRole::OPTIONAL_WAREHOUSE_SCOPE_PERMISSIONS —
  # manage_products' exclusion scope) stays unset, as Role Edit leaves it; a
  # spec that needs it sets it explicitly (grant_optional_scope!).
  def warehouse_scopable(permissions) = permissions.map(&:to_s) & PermissionRole::REQUIRED_WAREHOUSE_SCOPE_PERMISSIONS

  # Gives `permission`'s OPTIONAL warehouse scope on the user's role:
  # "branch_warehouse", or "selected_warehouses" listing `warehouses`.
  def grant_optional_scope!(user, permission, scope: "selected_warehouses", warehouses: [])
    raise ArgumentError, "#{permission} has no optional scope" unless PermissionRole.optional_warehouse_scope?(permission)

    role = user.permission_role
    role.update!(permission_scopes: role.permission_scopes.merge(permission.to_s => scope))
    select_warehouses!(role, warehouses, permissions: [ permission.to_s ]) if scope == "selected_warehouses"
    user.reload
  end

  # A role whose every held warehouse-scopable permission gets `scope`. For
  # "selected_warehouses" the list is `warehouses:` — by default every
  # operational warehouse the business has AT THIS MOMENT (a warehouse created
  # later is NOT included, as in the application).
  def scoped_inventory_role(business, permissions, scope: "selected_warehouses", warehouses: nil,
                            name: "Role #{SecureRandom.hex(4)}")
    permissions = permissions.map(&:to_s).uniq
    scopable    = warehouse_scopable(permissions)
    role = business.permission_roles.create!(name: name, permissions: permissions,
                                             permission_scopes: scopable.index_with { scope })
    select_warehouses!(role, warehouses || Warehouse.where(business_id: business.id).operational.to_a) if scope == "selected_warehouses"
    role
  end

  # PermissionRole.create!-compatible: creates the role with exactly these
  # attributes; every held warehouse-scopable permission WITHOUT a scope in
  # `permission_scopes:` gets an explicit "selected_warehouses" scope listing
  # `warehouses:` (default: the business's current operational warehouses).
  # Scopes given explicitly are kept as they are.
  def inventory_role!(business, permissions:, name: "Role #{SecureRandom.hex(4)}", permission_scopes: {}, warehouses: nil, **attributes)
    permissions = Array(permissions).map(&:to_s).uniq
    given       = (permission_scopes || {}).to_h.transform_keys(&:to_s)
    missing     = warehouse_scopable(permissions).reject { |permission| given[permission].present? }
    role = business.permission_roles.create!(name: name, permissions: permissions,
                                             permission_scopes: given.merge(missing.index_with { "selected_warehouses" }),
                                             **attributes)
    list = warehouses || Warehouse.where(business_id: business.id).operational.to_a
    select_warehouses!(role, list, permissions: missing) if missing.any?
    role
  end

  # Replaces the Selected Warehouses list of `permissions` (default: every
  # held permission whose scope is selected_warehouses) on `role`.
  def select_warehouses!(role, warehouses, permissions: nil)
    permissions ||= role.warehouse_scopes.select { |_, scope| scope == "selected_warehouses" }.keys
    PermissionRoleWarehouseScope.where(permission_role_id: role.id, permission: permissions).delete_all
    permissions.product(Array(warehouses).flatten.compact).each do |permission, warehouse|
      PermissionRoleWarehouseScope.create!(business_id: role.business_id, permission_role_id: role.id,
                                           permission: permission, warehouse: warehouse)
    end
    role
  end

  # Gives the user's role a Selected Warehouses scope listing exactly
  # `warehouses` for every warehouse-scopable permission it holds.
  def restrict_to_warehouses!(user, *warehouses)
    role = user.permission_role
    scopable = warehouse_scopable(role.permissions)
    role.update!(permission_scopes: role.permission_scopes.merge(scopable.index_with { "selected_warehouses" }))
    select_warehouses!(role, warehouses, permissions: scopable)
    user.reload
  end

  # Narrows the user's role to Selected Warehouses for every warehouse-
  # scopable permission it holds: the first call in an example selects exactly
  # `warehouse`, later calls add to that list (what a spec meant by giving a
  # user "their warehouses"). Real scope rows on the user's role.
  def assign_warehouse!(user, *warehouses)
    @narrowed_roles ||= {}
    role = user.permission_role
    raise ArgumentError, "assign_warehouse! needs a user with a role" if role.nil?

    current = @narrowed_roles.fetch(role.id, [])
    @narrowed_roles[role.id] = (current + warehouses.flatten).uniq
    restrict_to_warehouses!(user, *@narrowed_roles[role.id])
  end

  # Removes warehouses from a list built with assign_warehouse!.
  def unassign_warehouse!(user, *warehouses)
    role = user.permission_role
    @narrowed_roles[role.id] = @narrowed_roles.fetch(role.id, []) - warehouses.flatten
    restrict_to_warehouses!(user, *@narrowed_roles[role.id])
  end

  # Adds permissions to a user's role, each with the same explicit scope
  # (and, for selected_warehouses, the same list) as `like` — or every
  # operational warehouse of the business when the role has none yet.
  # Grants inventory permissions scoped to `warehouses` to any user — extending
  # their role, or giving them one (with the inventory viewer permissions) when they have none.
  def grant_inventory_permissions!(user, *permissions, warehouses:)
    return add_inventory_permissions!(user, *permissions, warehouses: warehouses) if user.permission_role

    role = inventory_role!(user.business, permissions: (INVENTORY_VIEW_PERMISSIONS + permissions.flatten.map(&:to_s)).uniq, warehouses: warehouses)
    user.update_column(:permission_role_id, role.id)
    user.reload
  end

  def add_inventory_permissions!(user, *permissions, warehouses: nil)
    role = user.permission_role
    added = permissions.flatten.map(&:to_s) - role.permissions
    scopable = warehouse_scopable(added)
    role.update!(permissions: role.permissions + added,
                 permission_scopes: role.permission_scopes.merge(scopable.index_with { "selected_warehouses" }))
    list = warehouses || Warehouse.where(business_id: role.business_id).operational.to_a
    select_warehouses!(role, list, permissions: scopable) if scopable.any?
    user.reload
  end

  # What the retired view_inventory used to open (2026-11-29), as its explicit
  # replacements — for fixtures of "an inventory viewer". Never a compatibility
  # path: the app does not recognize view_inventory.
  INVENTORY_VIEW_PERMISSIONS = %w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests
                                  view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation].freeze

  def inventory_viewer_permissions = INVENTORY_VIEW_PERMISSIONS
end

RSpec.configure { |config| config.include InventoryScopeHelpers }
