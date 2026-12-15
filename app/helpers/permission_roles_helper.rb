# Display helpers for the role screens (Role Edit, role page). They only
# DESCRIBE the permission catalogue and a role's saved data — the backend
# (PermissionRole validations, policies, OrganizationAccess::RoleWarehouseScopes)
# stays authoritative for every permission, scope and dependency.
module PermissionRolesHelper
  # The permission groups shown together as the "Inventory & Warehouses" module.
  INVENTORY_GROUPS = %i[inventory stock_issues stock_transfers].freeze

  # Reports and exports that belong to the inventory module's picture.
  INVENTORY_REPORT_PERMISSIONS = %w[view_inventory_reports view_stock_count_reports view_stock_valuation].freeze

  # What kind of thing a permission lets the holder do — derived from its
  # key, for a badge and the role summary (never used to authorize).
  #   :report  sees reports       :view     sees documents / lists
  #   :approve decides on others' work (approve, reject, post a count)
  #   :post    executes a stock posting (receiving, confirming an issue, resolving)
  #   :export  downloads data     :operate  creates or changes documents
  #   :manage  administers catalogue records (warehouses, products, suppliers)
  # Keys whose prefix misleads are listed explicitly (P3, 2026-11-28).
  CAPABILITY_OVERRIDES = {
    "confirm_goods_receipts" => :post,               # receiving: posts the receipt's stock
    "confirm_stock_issues" => :post,                 # posts the stock deduction
    "resolve_stock_transfer_discrepancies" => :post, # returns or writes off stock
    "confirm_purchase_request_advances" => :operate, # reverses / cancels advances
    # Catalogue administration (2026-11-29): create / edit / delete records.
    "manage_warehouses" => :manage,
    "manage_products" => :manage,
    "manage_suppliers" => :manage
  }.freeze

  def permission_capability(permission)
    key = permission.to_s
    return CAPABILITY_OVERRIDES[key] if CAPABILITY_OVERRIDES.key?(key)
    return :report if INVENTORY_REPORT_PERMISSIONS.include?(key) || key.end_with?("_reports") && key.start_with?("view_")
    return :export if key.start_with?("export_")
    return :view if key.start_with?("view_")
    return :approve if key.start_with?("approve_", "confirm_", "post_", "reject_", "resolve_")

    :operate
  end

  # P6.1 (2026-11-28): how Role Edit DISPLAYS the inventory permissions — seven
  # workflow sections over the unchanged catalogue groups above. Presentation
  # only: PERMISSION_GROUPS, the keys, dependencies, scopes and saving are
  # untouched, and every inventory permission appears in exactly one section
  # (spec/requests/admin/permission_role_inventory_sections_spec.rb).
  INVENTORY_DISPLAY_SECTIONS = {
    access_catalogue: %w[view_warehouses manage_warehouses view_products manage_products view_suppliers manage_suppliers
                         manage_inventory],
    reports: %w[view_inventory_reports view_stock_valuation],
    goods_receiving: %w[view_goods_receipts create_goods_receipts approve_goods_receipts confirm_goods_receipts
                        void_goods_receipts],
    purchasing: %w[view_purchase_requests create_purchase_requests approve_purchase_requests manage_purchase_request_advances
                   confirm_purchase_request_advances],
    stock_issues: %w[view_stock_issues create_stock_issues approve_stock_issues confirm_stock_issues cancel_stock_issues
                     void_stock_issues quick_issue_stock],
    stock_transfers: %w[view_stock_transfers create_stock_transfers edit_pending_stock_transfers approve_stock_transfers
                        reject_stock_transfers cancel_stock_transfers dispatch_stock_transfers receive_stock_transfers
                        resolve_stock_transfer_discrepancies self_approve_stock_transfers manage_stock_transfers],
    counts_adjustments: %w[view_stock_count_reports manage_stock_counts post_stock_counts view_stock_adjustments]
  }.freeze

  # Access & Catalogue's sub-groups (2026-11-29): View (read-only) and Manage
  # per catalogue resource. manage_inventory is shown
  # apart (INVENTORY_BROAD_PERMISSIONS). Display only.
  INVENTORY_CATALOGUE_GROUPS = {
    warehouses: %w[view_warehouses manage_warehouses],
    products: %w[view_products manage_products],
    suppliers: %w[view_suppliers manage_suppliers]
  }.freeze

  # Shown apart, with these labels (display only — no behaviour attaches).
  INVENTORY_BROAD_PERMISSIONS = %w[manage_inventory].freeze
  INVENTORY_PERMISSION_BADGES = {
    "manage_inventory" => %i[broad transitional],
    "manage_stock_transfers" => %i[legacy]
  }.freeze

  # P6.3: which transfer warehouse(s) a step's OWN scope must include, as
  # Inventory::StockTransferWorkflow checks them (dispatch reach: :source,
  # receive reach: :destination, the rest both ends through ONE permission —
  # WarehouseReach.permits_together?). Viewing (either end) and the older
  # manage_stock_transfers carry no tag.
  INVENTORY_TRANSFER_ENDPOINTS = {
    "create_stock_transfers" => :both, "edit_pending_stock_transfers" => :both, "approve_stock_transfers" => :both,
    "reject_stock_transfers" => :both, "cancel_stock_transfers" => :both, "resolve_stock_transfer_discrepancies" => :both,
    "dispatch_stock_transfers" => :source, "receive_stock_transfers" => :destination
  }.freeze

  def inventory_transfer_endpoint(permission) = INVENTORY_TRANSFER_ENDPOINTS[permission.to_s]

  def inventory_display_sections = INVENTORY_DISPLAY_SECTIONS

  # P6.3: the live summary's starting values, from what the form renders (the
  # browser recomputes them from the live fields). Never merges scopes: every
  # permission is counted on its own scope.
  #   selections: { permission => [warehouse_id] }   options: the picker options
  def inventory_form_summary(role, selections:, options:)
    summary = { enabled: 0, total: 0, scoped: 0, business_wide: 0, branch: 0, selected: 0, all: 0,
                warnings: [], sections: {} }
    INVENTORY_DISPLAY_SECTIONS.each do |section, permissions|
      summary[:total] += permissions.size
      held = permissions.select { role.has_permission?(_1) }
      summary[:enabled] += held.size
      summary[:sections][section] = held.size
      held.each do |permission|
        next summary[:business_wide] += 1 unless PermissionRole.warehouse_scopable?(permission)

        summary[:scoped] += 1
        state = inventory_scope_state(role, permission, selections: selections, options: options)
        case state
        when :branch then summary[:branch] += 1
        when :selected then summary[:selected] += 1
        when :all then summary[:selected] += 1
                       summary[:all] += 1
        when :unscoped then nil # an optional scope left unset: valid, not a warning
        else summary[:warnings] << [ permission, section ]
        end
      end
    end
    summary
  end

  # The chip state of one warehouse-scoped permission, as its row renders it.
  def inventory_scope_state(role, permission, selections:, options:)
    offered = options.select { _1[:grantable_for].include?(permission) }
    wanted  = Array(selections[permission]).map(&:to_i)
    inventory_scope_summary(granted: role.has_permission?(permission),
                            scope: role.scope_for(permission).presence_in(PermissionRole::WAREHOUSE_SCOPE_OPTIONS),
                            selected_ids: offered.map { _1[:id] } & wanted, offered: offered,
                            optional: PermissionRole.optional_warehouse_scope?(permission))[:state]
  end

  def inventory_summary_labels
    s = "admin.permission_roles.inventory_sections.summary"
    %i[enabled scoped business_wide branch selected all warnings].to_h do |key|
      [ key, t("#{s}.#{key}", count: "__COUNT__", total: "__TOTAL__") ]
    end.merge(section_titles: INVENTORY_DISPLAY_SECTIONS.keys.to_h { [ _1, t("admin.permission_roles.inventory_sections.titles.#{_1}") ] })
  end

  # The section's data-group / DOM id (prefixed: the catalogue has its own
  # "reports" and "stock_issues" groups).
  def inventory_section_group(section) = "inventory_#{section}"

  def inventory_permission_badges(permission) = INVENTORY_PERMISSION_BADGES.fetch(permission.to_s, [])

  # The section's selected warehouse-scoped permissions the server would
  # refuse to save: no scope chosen, or Selected warehouses with none ticked.
  # selections: { permission => [warehouse_id] } (as the form renders them).
  def inventory_section_missing_scopes(role, permissions, selections)
    permissions.select do |permission|
      next false unless role.has_permission?(permission) && PermissionRole.warehouse_scopable?(permission)

      scope = role.scope_for(permission).presence_in(PermissionRole::WAREHOUSE_SCOPE_OPTIONS)
      next false if scope.nil? && PermissionRole.optional_warehouse_scope?(permission)

      scope.nil? || (scope == "selected_warehouses" && Array(selections[permission]).compact_blank.empty?)
    end
  end

  # P6.2: the scope chip of one warehouse-scoped permission row — the same
  # states the picker's JavaScript computes from the live form fields.
  #   :not_granted  the permission is not ticked
  #   :missing      no scope chosen          :empty  Selected warehouses, none
  #   :unscoped     no scope chosen on an OPTIONAL scope (optional: true) — valid
  #   :branch       Branch warehouse         :all    every active warehouse offered
  #   :selected     some of them             (both lists are explicit)
  # offered: the picker options grantable for this permission.
  def inventory_scope_summary(granted:, scope:, selected_ids:, offered:, optional: false)
    s = "admin.permission_roles.warehouse_scope.chip"
    listable = offered.select { _1[:active] }.map { _1[:id] }
    state = if !granted then :not_granted
    elsif scope.blank? then (optional ? :unscoped : :missing)
    elsif scope == "branch_warehouse" then :branch
    elsif selected_ids.empty? then :empty
    elsif listable.any? && (listable - selected_ids).empty? then :all
    else :selected
    end
    label = case state
    when :all then t("#{s}.all", count: selected_ids.size)
    when :selected then t("#{s}.selected", count: selected_ids.size)
    else t("#{s}.#{state}")
    end
    { state: state, label: label }
  end

  # The same chip texts for the picker's JavaScript (__COUNT__ is filled in).
  def inventory_scope_chip_labels
    s = "admin.permission_roles.warehouse_scope.chip"
    %i[not_granted missing unscoped empty branch].to_h { [ _1, t("#{s}.#{_1}") ] }
      .merge(all: t("#{s}.all", count: "__COUNT__"), selected: t("#{s}.selected", count: "__COUNT__"),
             picker_count: t("admin.permission_roles.warehouse_scope.picker.count", count: "__COUNT__"))
  end

  # P6.5: the role AS SAVED, for Review changes (compared in the browser with
  # the live form). Warehouse ids are kept as the rows carry them: only those
  # offered for that permission (options_for). nil role: a new role.
  def role_form_snapshot(saved_role, selections:, options:)
    return { new: true, name: "", description: "", workspace: PermissionRole.new.workspace, permissions: [], scopes: {}, selections: {} } unless saved_role

    offered = ->(perm) { options.select { _1[:grantable_for].include?(perm) }.map { _1[:id] } }
    # Each scope as its field renders it: a stored value the select offers, or
    # blank — a branch scope has no default (2026-12-06) and a retired value
    # (branch / area / business) renders unchosen, like a missing one.
    scopes = (PermissionRole::SCOPABLE_PERMISSIONS | PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS).to_h do |perm|
      [ perm, saved_role.scope_for(perm).presence_in(PermissionRole.scope_options_for(perm)).to_s ]
    end
    { new: false, name: saved_role.name.to_s, description: saved_role.description.to_s, workspace: saved_role.workspace.to_s,
      permissions: Array(saved_role.permissions) & PermissionRole::ALL_PERMISSIONS, # never a retired key on the page
      scopes: scopes,
      selections: selections.to_h { |perm, ids| [ perm.to_s, (offered.call(perm.to_s) & Array(ids).map(&:to_i)).map(&:to_s) ] }
                            .slice(*PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS) }
  end

  # P6.5: { permission => [message] } for the role's errors that name the
  # permissions they concern (PermissionRole / RoleWarehouseScopeSave attach
  # them as error details; the messages are unchanged), so Role Edit can show
  # each one on its row. The server alone decides them.
  def role_error_permissions(role)
    @role_error_permissions ||= {}
    @role_error_permissions[role.object_id] ||= role.errors.objects.each_with_object({}) do |error, map|
      Array(error.options[:permissions]).each { |perm| (map[perm.to_s] ||= []) << error.message }
    end
  end

  def inventory_permission_group?(group) = INVENTORY_GROUPS.include?(group.to_sym)

  # ── Role Edit layout (2026-12-06) ─────────────────────────────────────────
  # Two panels: a sidebar of permission areas and the selected area's
  # permissions. Display only — the permissions, their catalogue groups,
  # dependencies and scopes are PermissionRole's, unchanged. Every catalogue
  # group appears exactly once: one not listed here falls into :other, and
  # the inventory groups appear as INVENTORY_DISPLAY_SECTIONS
  # (spec/helpers/permission_roles_helper_role_editor_spec.rb).
  ROLE_EDITOR_AREAS = {
    people: %i[employees employee_onboarding insurance obligations performance],
    time_attendance: %i[attendance shifts requests],
    payroll: %i[payroll adjustments],
    finance: %i[daily_reconciliation deposit_verification pos_import finance_overview expenses expense_administration
                expense_reports employee_balances],
    inventory: [], # the seven INVENTORY_DISPLAY_SECTIONS
    laundry: %i[laundry_operations laundry_cost_reports],
    system: %i[reports settings administration]
  }.freeze

  # Sidebar / panel icon per item: a MainNavHelper / WorkspaceHelper icon key,
  # or one of ROLE_EDITOR_EXTRA_ICONS.
  ROLE_EDITOR_ICONS = {
    details: :details, employees: :employees, employee_onboarding: :employee_data_requests, insurance: :insurance,
    obligations: :obligations, performance: :performance, attendance: :attendance, shifts: :shift_types,
    requests: :requests, payroll: :payroll, adjustments: :pay_adjustments, daily_reconciliation: :reconciliation,
    deposit_verification: :deposit_verification, pos_import: :pos_imports, finance_overview: :finance,
    expenses: :expenses, expense_administration: :categories, expense_reports: :reports, employee_balances: :custody,
    laundry_operations: :laundry, laundry_cost_reports: :cost_summary, reports: :reports, settings: :admin_settings,
    administration: :administration, inventory_access_catalogue: :warehouses, inventory_reports: :reports,
    inventory_goods_receiving: :receipts, inventory_purchasing: :purchasing, inventory_stock_issues: :issues,
    inventory_stock_transfers: :transfers, inventory_counts_adjustments: :stocktake
  }.freeze

  ROLE_EDITOR_EXTRA_ICONS = {
    details: '<circle cx="12" cy="12" r="10"/><line x1="12" y1="16" x2="12" y2="12"/><line x1="12" y1="8" x2="12.01" y2="8"/>',
    insurance: '<path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z"/>',
    # A clipboard list, drawn here (not borrowed from the navigation's
    # obligations icon) so this helper stays outside the Attendance & Payroll
    # obligation boundary (spec/architecture/attendance_payroll_obligation_boundary_spec.rb).
    obligations: '<path d="M9 5H7a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V7a2 2 0 0 0-2-2h-2"/>' \
                 '<rect x="9" y="3" width="6" height="4" rx="1"/><path d="M9 12h6M9 16h4"/>'
  }.freeze

  # One sidebar entry: a catalogue group (group) or an inventory display
  # section (section). key is its panel's data-group.
  RoleEditorItem = Struct.new(:key, :group, :section, :permissions, keyword_init: true) do
    def inventory? = !section.nil?
    def panel_id = inventory? ? key : "permission-group-#{key}"
  end

  # [[area, [RoleEditorItem]]] in sidebar order.
  def role_editor_areas
    @role_editor_areas ||= begin
      areas = ROLE_EDITOR_AREAS.map { |area, groups| [ area, area == :inventory ? role_editor_inventory_items : role_editor_group_items(groups) ] }
      other = PermissionRole::PERMISSION_GROUPS.keys - ROLE_EDITOR_AREAS.values.flatten - INVENTORY_GROUPS
      areas << [ :other, role_editor_group_items(other) ] if other.any?
      areas.reject { |_, items| items.empty? }
    end
  end

  def role_editor_group_items(groups)
    groups.select { PermissionRole::PERMISSION_GROUPS.key?(_1) }.map do |group|
      RoleEditorItem.new(key: group.to_s, group: group, permissions: PermissionRole::PERMISSION_GROUPS[group])
    end
  end

  def role_editor_inventory_items
    INVENTORY_DISPLAY_SECTIONS.map do |section, perms|
      RoleEditorItem.new(key: inventory_section_group(section), section: section, permissions: perms)
    end
  end

  # The panel shown first: the first one holding a refused permission; Role
  # details for a new role or another refused field; otherwise the first area
  # the role uses (else the first area).
  def role_editor_initial_panel(role, errors_by_perm)
    items  = role_editor_areas.flat_map(&:last)
    failed = items.find { |entry| entry.permissions.any? { errors_by_perm.key?(_1) } }
    return failed.key if failed
    return "details" if role.new_record? || role.errors.any?

    (items.find { |entry| entry.permissions.any? { role.has_permission?(_1) } } || items.first).key
  end

  def role_editor_icon(key, size: 16)
    icon = ROLE_EDITOR_ICONS.fetch(key.to_sym, :administration)
    body = ROLE_EDITOR_EXTRA_ICONS[icon]
    return nav_icon(icon, size: size) unless body

    # Static, developer-authored SVG markup (no user input).
    %(<svg width="#{size}" height="#{size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">#{body}</svg>).html_safe # rubocop:disable Rails/OutputSafety
  end

  # Permissions that require `permission` (the reverse of PERMISSION_DEPENDENCIES).
  def permission_required_by(permission) = PermissionRole::PERMISSION_DEPENDENTS.fetch(permission.to_s, [])

  # The search text of a permission card: its name, description and key.
  def permission_search_text(permission)
    [ t("admin.permission_roles.permissions.#{permission}"),
      t("admin.permission_roles.permission_descriptions.#{permission}", default: ""), permission.to_s ].join(" ").downcase
  end

  InventoryRow = Struct.new(:permission, :capability, :scope, :warehouse_names, :hidden_count, keyword_init: true)

  # One row per inventory permission the role holds: what it allows and where.
  # selections: { permission => [warehouse_id] }; names: { warehouse_id => name }
  # (only warehouses the viewer reaches themselves; the rest are counted).
  def inventory_access_rows(role, selections:, names:)
    groups = PermissionRole::PERMISSION_GROUPS.values_at(*INVENTORY_GROUPS).flatten
    (groups & Array(role.permissions)).map do |permission|
      scope = role.warehouse_scope_for(permission)
      ids   = scope == "selected_warehouses" ? Array(selections[permission]) : []
      shown = ids.filter_map { names[_1] }
      InventoryRow.new(permission: permission, capability: permission_capability(permission), scope: scope,
                       warehouse_names: shown, hidden_count: ids.size - shown.size)
    end
  end

  # Plain answers for the role page: reports, exports, approvals, operations.
  def inventory_access_answers(role, rows)
    held = rows.map(&:permission)
    { reports:   role.has_permission?("view_inventory_reports"),
      exports:   role.has_permission?("view_inventory_reports") && role.has_permission?("export_reports"),
      approvals: rows.select { _1.capability == :approve }.map(&:permission),
      operations: rows.select { %i[operate post].include?(_1.capability) }.map(&:permission),
      umbrella:  held.include?("manage_inventory") }
  end
end
