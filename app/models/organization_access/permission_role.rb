class PermissionRole < ApplicationRecord
  belongs_to :business
  has_many   :users, dependent: :nullify
  # Selected Branches lists (OrganizationAccess::RoleBranchScopes). Rows are
  # removed with the role by the ON DELETE CASCADE composite foreign key.
  has_many   :branch_scopes, class_name: "PermissionRoleBranchScope", inverse_of: :permission_role

  ROLE_TYPES = %w[branch_manager area_manager accountant employee].freeze

  # Workspace controls which sidebar layout users of this role see.
  # :employee   → flat personal sidebar (attendance, shifts, requests, payroll)
  # :management → grouped management sidebar (all operational sections)
  # Intentionally independent of role_type: a "Cashier Supervisor" could have
  # role_type nil but workspace :employee, for example. The enum provides
  # employee_workspace? / management_workspace? predicates and eliminates
  # raw "employee"/"management" strings throughout the codebase.
  enum :workspace, { employee: "employee", management: "management" },
       suffix: :workspace, default: "management"

  PERMISSION_GROUPS = {
    employees:             %w[view_employees manage_employees manage_salary_profiles view_salary_history
                               view_salary_payment_holds manage_salary_payment_holds
                               export_employees export_employee_identity export_employee_id_documents],
    # Employee Add Requests (طلبات إضافة موظف) — the onboarding workflow, kept
    # separate from employee management: none of these grants editing
    # employees, salary, branches, permissions, payroll or attendance.
    employee_onboarding:   %w[create_employee_requests view_employee_requests view_all_employee_requests
                               review_employee_requests approve_employee_requests
                               reject_employee_requests request_employee_changes],
    insurance:             %w[view_employee_insurance manage_employee_insurance],
    attendance:            %w[view_attendance manage_attendance delete_attendance manage_devices],
    payroll:               %w[view_payroll view_draft_payroll view_payroll_analytics view_payroll_audit_log
                               create_payroll regenerate_payroll submit_payroll_review
                               complete_branch_review approve_payroll_items
                               manage_payroll_overrides manage_payroll_deduction_waivers
                               manage_payroll_addition_cancellations
                               finalize_payroll pay_payroll reopen_payroll delete_payroll
                               pay_advances],
    adjustments:           %w[view_adjustments manage_adjustments approve_adjustments edit_approved_adjustments],
    requests:              %w[view_requests approve_requests],
    shifts:                %w[view_shifts manage_shifts assign_shifts manage_holidays],
    # view_dashboard / view_reports: temporarily unused since the Home consolidation
    # (2026-12-02) — Operations and the Home analytics section were merged into the
    # permission-driven Home. Kept (and role assignments untouched) until a separate
    # retirement task decides their fate.
    reports:               %w[view_dashboard view_reports export_reports],
    # Catalogue access (2026-11-29): View (read-only) and Manage per resource —
    # warehouses, products, suppliers — and a View per inventory document.
    # view_inventory / manage_product_availability: RETIRED_PERMISSIONS (2026-11-29).
    inventory:             %w[manage_inventory view_inventory_reports view_stock_valuation
                               view_warehouses manage_warehouses view_products view_suppliers
                               manage_suppliers manage_products
                               view_goods_receipts create_goods_receipts approve_goods_receipts
                               confirm_goods_receipts void_goods_receipts
                               manage_stock_transfers view_stock_adjustments
                               manage_stock_counts post_stock_counts view_stock_count_reports
                               view_purchase_requests create_purchase_requests approve_purchase_requests
                               manage_purchase_request_advances confirm_purchase_request_advances],
    # Stock Issue & Quick Issue — one permission per operation
    # (Inventory::StockIssueAuthorization). quick_issue_stock is independent
    # of the standard ones. (manage_stock_issues: RETIRED_PERMISSIONS.)
    stock_issues:          %w[view_stock_issues create_stock_issues approve_stock_issues confirm_stock_issues
                               cancel_stock_issues void_stock_issues quick_issue_stock],
    # Stock Transfers — one permission per operation
    # (Inventory::StockTransferAuthorization). Independent of each other and
    # of manage_stock_transfers (legacy: still view + create only, never
    # approve / edit pending / reject / cancel). None of them grants
    # warehouse access.
    stock_transfers:       %w[view_stock_transfers create_stock_transfers approve_stock_transfers
                               edit_pending_stock_transfers reject_stock_transfers cancel_stock_transfers
                               dispatch_stock_transfers receive_stock_transfers resolve_stock_transfer_discrepancies
                               self_approve_stock_transfers],
    performance:           %w[view_performance_dashboard view_notes view_monthly_reviews
                               view_performance_reports manage_evaluation_templates
                               create_observations manage_reviews finalize_reviews],
    daily_reconciliation:  %w[create_till_session
                               view_daily_reconciliation
                               view_session_totals
                               view_reconciliation_workflow
                               view_reconciliation_insights
                               close_till_session
                               accept_till_handover
                               create_till_deposit
                               verify_daily_reconciliation
                               edit_session_totals
                               edit_day_close_amounts
                               void_till_handover
                               reverse_till_handover
                               adjust_till_handover
                               void_till_deposit
                               settle_remaining_deposit_balance
                               receive_shortage_settlement_cash
                               view_own_employee_reconciliation_summary
                               view_all_employee_reconciliation_summary
                               correct_opening_float
                               view_sales_transactions_verification
                               manage_sales_import
                               manage_bank_disputes
                               process_till_refund],
    finance_overview:      %w[view_finance_dashboard],
    pos_import:            %w[view_pos_import manage_pos_import],
    expenses:              %w[view_expenses create_expenses edit_expenses approve_expenses
                               record_expense_payments],
    expense_administration: %w[manage_expense_categories manage_expense_types
                                manage_expense_tags manage_recurring_expenses
                                manage_payment_methods],
    employee_balances:     %w[view_employee_balances manage_employee_balances
                               create_balance_requests approve_balance_requests],
    expense_reports:       %w[view_expense_reports],
    deposit_verification:  %w[view_deposit_verification
                               import_bank_statement
                               verify_deposits
                               manual_match_deposits
                               ignore_deposits
                               delete_import],
    settings:              %w[manage_settings manage_branches],
    obligations:           %w[manage_obligations],
    # monitor_audit_failures: the business audit-failure dashboard (R3.1) — business
    # level, never in a role preset; owners have it implicitly.
    administration:        %w[manage_roles monitor_audit_failures],
    # Simplified to match the active transfer-driven workflow (Towel Balances
    # -> Towel Transfers -> Dispatch -> Receipt Confirmation -> Adjustments).
    # declare_dirty_towels/dispatch_clean_towels were never checked by any
    # policy/controller — towel condition is inferred from branch_type (see
    # TowelTransfer.infer_towel_status), not declared by the user.
    # manage_laundry_batches/record_batch_consumption/complete_laundry_batches
    # protected the LaundryBatch workflow, which is deliberately not part of
    # normal navigation (see _sidebar.html.erb) — that model/controller/data
    # are preserved, just no longer reachable through the permission system
    # for non-owners (see LaundryBatchPolicy, unchanged).
    laundry_operations:    %w[view_towel_balances create_towel_transfers
                               confirm_towel_receipt adjust_towel_balances
                               configure_towel_usage_expectations],
    # Split out from laundry_operations deliberately: these expose payroll
    # cost and business-wide financial figures, which normal laundry staff
    # (granted laundry_operations) must not automatically get — mirrors how
    # finance_overview/expense_reports are split out from the base expenses
    # group for the same sensitivity reason.
    laundry_cost_reports: %w[view_laundry_consumption_reports view_laundry_cost_reports
                              manage_laundry_cost_settings]
  }.freeze

  # Retired inventory permissions (owner decision 2026-11-28, replacing the
  # earlier "keep read-only" rule). Verified against the catalogue, the code
  # and the migration history: in no group, checked by no code, granting
  # nothing. They are not valid values any more: every role save drops them
  # (with their stored scope value; RoleWarehouseScopes.replace! drops their
  # selection rows), nothing can grant them again, and roles still holding
  # one are cleaned by OrganizationAccess::RetiredPermissionCleanup (run only
  # with the owner's approval).
  #   manage_stock_receipts   — replaced in July 2026 by create / confirm /
  #     void_goods_receipts (migrations 20260716090100 and 20260717091600
  #     backfilled them onto every role that held it).
  #   manage_stock_issues     — replaced by create_stock_issues (never copied
  #     to the new keys; Inventory::StockIssueAuthorization).
  #   access_all_warehouses / manage_warehouse_access — removed with the
  #     legacy warehouse access system (2026-11-27); no scope can be "all".
  # view_inventory / manage_product_availability: retired 2026-11-29 (owner
  # decision) — replaced by the explicit View / Manage permissions (View
  # Products, View Suppliers, View Warehouses, View Goods Receipts, View
  # Purchase Requests, View Stock Adjustments, View Stock Count Reports, View
  # Stock Transfers, View Stock Valuation; availability: Manage Warehouses).
  RETIRED_PERMISSIONS = %w[manage_stock_receipts manage_stock_issues access_all_warehouses manage_warehouse_access
                           view_inventory manage_product_availability].freeze

  def self.retired_permission?(perm) = RETIRED_PERMISSIONS.include?(perm.to_s)

  # Every grantable — and every valid — permission (the catalogue Role Edit offers).
  ALL_PERMISSIONS = PERMISSION_GROUPS.values.flatten.freeze

  # The inventory permissions (their groups + the retired inventory keys) —
  # every change to them on a role is audited (OrganizationAccess::RoleWarehouseScopeSave),
  # including a retired key dropped by a save.
  INVENTORY_PERMISSIONS = (PERMISSION_GROUPS.values_at(:inventory, :stock_issues, :stock_transfers).flatten +
                           RETIRED_PERMISSIONS).freeze

  # Default permission sets per role archetype. Applied when a new PermissionRole
  # is created with a role_type and no permissions have been manually chosen.
  DEFAULT_PERMISSIONS_BY_ROLE_TYPE = {
    "branch_manager" => %w[
      view_dashboard view_reports
      view_expenses create_expenses
      view_employee_balances create_balance_requests
      view_employees view_attendance view_shifts assign_shifts
      view_requests view_payroll complete_branch_review
      view_adjustments
      view_performance_dashboard view_notes view_monthly_reviews
      view_daily_reconciliation
    ],
    "area_manager" => %w[
      view_dashboard view_reports export_reports
      view_expenses create_expenses edit_expenses approve_expenses record_expense_payments
      view_employee_balances create_balance_requests
      view_employees manage_employees view_attendance
      view_shifts assign_shifts
      view_requests approve_requests
      view_payroll view_draft_payroll complete_branch_review
      view_adjustments approve_adjustments
      view_performance_dashboard view_notes view_monthly_reviews view_performance_reports
    ],
    "accountant" => %w[
      view_dashboard view_reports export_reports
      view_finance_dashboard
      view_expenses create_expenses edit_expenses approve_expenses record_expense_payments
      manage_expense_categories manage_expense_types manage_expense_tags manage_recurring_expenses
      view_employee_balances manage_employee_balances create_balance_requests approve_balance_requests
      view_expense_reports
      view_payroll view_draft_payroll view_payroll_analytics view_payroll_audit_log
      view_salary_payment_holds
      view_adjustments approve_adjustments
      view_products view_suppliers view_goods_receipts view_purchase_requests view_stock_adjustments
      view_stock_transfers view_stock_valuation view_inventory_reports view_stock_count_reports
      view_deposit_verification import_bank_statement
      view_sales_transactions_verification manage_sales_import
      view_pos_import manage_pos_import
    ],
    "employee" => %w[
      view_employee_balances create_balance_requests
      view_requests
      view_own_employee_reconciliation_summary
      view_monthly_reviews
    ]
  }.freeze

  # Permissions where "which employees?" matters — these support data scopes.
  # Global-operation permissions (settings, reports, admin) have no scope.
  #
  # Excluded from scoping:
  #   - finalize_payroll / pay_payroll / delete_payroll / reopen_payroll:
  #     period-level transitions; the period belongs to the whole business.
  #   - approve_payroll_items: a period-wide bulk action, not per-employee.
  #   - approve_adjustments / manage_devices / manage_shifts: global operations.
  #
  # complete_branch_review IS scopable — managers should be able to complete
  # reviews only for branches in their authorized scope.
  # Branch-scoped permissions: financial records (expenses, balance accounts) are
  # scoped by branch — resolved via BranchScope — rather than by employee.
  # They share the same SCOPE_OPTIONS (self/branch/area/business); the policy layer
  # picks which resolver applies. Listed separately, then merged into the canonical
  # SCOPABLE_PERMISSIONS so the role editor still renders one scope dropdown per
  # scopable permission.
  BRANCH_SCOPABLE_PERMISSIONS = %w[
    view_expenses create_expenses edit_expenses approve_expenses record_expense_payments
    view_employee_balances
    view_deposit_verification import_bank_statement verify_deposits manual_match_deposits ignore_deposits delete_import
    view_towel_balances create_towel_transfers confirm_towel_receipt
    view_laundry_consumption_reports
    view_pos_import manage_pos_import
  ].freeze

  # Management-level Daily Reconciliation permissions — the only DR permissions
  # that are scopable (branch/area/business) because they control cross-branch
  # data visibility. Cashier-level DR permissions (create_till_session,
  # view_session_totals, close_till_session, accept_till_handover,
  # create_till_deposit) are NOT scopable — they always operate on the current
  # branch session determined by the user's shift assignment.
  DR_MANAGEMENT_PERMISSIONS = %w[
    view_daily_reconciliation
    verify_daily_reconciliation
    edit_session_totals
    edit_day_close_amounts
    void_till_handover
    reverse_till_handover
    adjust_till_handover
    void_till_deposit
    settle_remaining_deposit_balance
    view_all_employee_reconciliation_summary
    view_sales_transactions_verification
    manage_sales_import
    manage_bank_disputes
    process_till_refund
  ].freeze

  # The Laundry permissions that are actually scopable (a subset of
  # laundry_operations/laundry_cost_reports — computed against
  # BRANCH_SCOPABLE_PERMISSIONS rather than listed again, so this stays correct
  # if a laundry permission's scopability ever changes).
  LAUNDRY_BRANCH_SCOPABLE_PERMISSIONS = (
    (PERMISSION_GROUPS[:laundry_operations] + PERMISSION_GROUPS[:laundry_cost_reports]) & BRANCH_SCOPABLE_PERMISSIONS
  ).freeze

  # Permissions where the minimum scope is "branch" — "Personal Only" (self)
  # makes no sense because these permissions always relate to a branch/laundry
  # operation, not an individual user's data. The permission form excludes
  # "self" for these, and scopes_are_valid rejects it server-side too.
  BRANCH_MINIMUM_SCOPE_PERMISSIONS = (DR_MANAGEMENT_PERMISSIONS + LAUNDRY_BRANCH_SCOPABLE_PERMISSIONS).freeze

  SCOPABLE_PERMISSIONS = (
    # obligations (manage_obligations): scopable since 2026-12-06 — its policy
    # resolves the employees it reaches from its own branch scope, and without
    # a scope (the retired manager default is gone) a non-owner could reach no one.
    PERMISSION_GROUPS.slice(:employees, :insurance, :attendance, :payroll, :adjustments, :requests, :shifts, :performance,
                            :obligations)
                     .values.flatten -
      %w[finalize_payroll pay_payroll delete_payroll reopen_payroll
         approve_payroll_items create_payroll regenerate_payroll submit_payroll_review
         view_draft_payroll view_payroll_audit_log
         export_employees export_employee_identity export_employee_id_documents
         approve_adjustments edit_approved_adjustments manage_devices manage_shifts manage_holidays
         manage_evaluation_templates view_performance_reports] +
    # Which submitters' requests a reviewer sees (requests carry no branch; the
    # submitter is the scoping key). Review/decision actions reuse this scope.
    %w[view_all_employee_requests] +
    BRANCH_SCOPABLE_PERMISSIONS +
    DR_MANAGEMENT_PERMISSIONS
  ).freeze

  # Branch access scopes (2026-12-06) — the ONLY source of branch-level and
  # employee-level access for every SCOPABLE_PERMISSIONS entry. Permission
  # Roles are the single source of truth; branch records carry no manager
  # assignments any more. Each held scopable permission MUST have one of these
  # (#branch_scopes_present); resolved by OrganizationAccess::BranchAccess:
  #   self                  the holder's own records only — no branch
  #   current_shift_branch  the branch of the holder's applicable shift on the
  #                         current business day (User#effective_branch_on with
  #                         BusinessDay.current) — an active branch of their own
  #                         business, or none
  #   selected_branches     exactly the branches listed for (role, permission)
  #                         in permission_role_branch_scopes; none listed = none
  #   all_branches          every branch of the holder's business, plus its
  #                         business-level records — granted by the owner only
  #                         (OrganizationAccess::PermissionGrants)
  # Anything else — a missing value, the retired branch/area/business values or
  # an unknown string — resolves to no branch access (fail closed).
  SCOPE_OPTIONS = %w[self current_shift_branch selected_branches all_branches].freeze
  SELF_SCOPE            = "self".freeze
  CURRENT_SHIFT_BRANCH  = "current_shift_branch".freeze
  SELECTED_BRANCHES     = "selected_branches".freeze
  ALL_BRANCHES          = "all_branches".freeze

  # Permissions whose records stay visible on the holder's OWN shift days
  # whatever the branch scope — DailyReconciliationPolicy::Scope always adds
  # the reconciliations whose branch and business date one of the user's own
  # shift assignments covered. Role Edit explains it for an empty Selected
  # Branches list (no authorization reads this list).
  OWN_SHIFT_DAYS_SCOPE_PERMISSIONS = %w[view_daily_reconciliation].freeze

  # The retired general scope values (manager-based, removed 2026-12-06).
  # Never valid, never mapped automatically: a role still holding one resolves
  # to no access until an administrator (or the owner-approved legacy
  # migration, OrganizationAccess::LegacyBranchScopeMigration) chooses a new
  # scope. Listed only so reports can name them.
  LEGACY_SCOPE_VALUES = %w[branch area business self_only branch_only business_wide].freeze

  # ── Inventory warehouse scopes — the ONLY source of inventory warehouse
  # access (approved 2026-11-27) ─────────────────────────────────────────────
  # WHERE an inventory permission may be used, configured per permission on
  # the role (permission_scopes, the same Role Edit dropdown as the data
  # scopes above, with their own values). Every warehouse-scopable permission
  # a role holds MUST have one (#warehouse_scopes_present); there is no
  # default, no fallback and no "all warehouses" value:
  #   branch_warehouse     the branch warehouse of the holder's shift branch on
  #                        today's business day (active sales branch only)
  #   selected_warehouses  exactly the warehouses listed for (role, permission)
  #                        in permission_role_warehouse_scopes (Inventory-owned;
  #                        written only through OrganizationAccess::RoleWarehouseScopes)
  # Resolved by Inventory::WarehouseAccess through
  # OrganizationAccess::WarehouseAccessProvider, each permission on its own.
  # A scope never grants a permission. Business owners are the only
  # unrestricted case (User#inventory_warehouse_ids).
  WAREHOUSE_SCOPE_OPTIONS = %w[branch_warehouse selected_warehouses].freeze

  # Warehouse-scopable permissions whose scope is OPTIONAL (2026-12-01, owner
  # decision): the permission itself is business-wide and works without a
  # scope; the scope only decides where its ONE warehouse operation applies.
  #   manage_products  the catalogue stays business-wide (ProductPolicy); its
  #                    warehouse scope limits only "Exclude this product from
  #                    this warehouse" (ProductWarehouseSettingPolicy#exclude?).
  #                    No scope = that operation reaches no warehouse.
  # Exempt from #warehouse_scopes_present and from the preset strip (I6), so
  # roles holding it keep saving unchanged.
  OPTIONAL_WAREHOUSE_SCOPE_PERMISSIONS = %w[manage_products].freeze

  # Inventory permissions whose use depends on a warehouse. Not listed (no
  # dropdown, no warehouse): the supplier catalogue permissions (business-wide
  # data); the legacy permissions are in no group at all. manage_products is
  # listed only for its optional exclusion scope (above).
  # self_approve_stock_transfers (DEC-1) has no warehouse: it only lifts the
  # "a different person approves" rule; the warehouses still come from
  # approve_stock_transfers' own scope.
  WAREHOUSE_SCOPABLE_PERMISSIONS = (
    PERMISSION_GROUPS.values_at(:inventory, :stock_issues, :stock_transfers).flatten -
      %w[view_suppliers manage_suppliers self_approve_stock_transfers]
  ).freeze

  def self.warehouse_scopable?(perm) = WAREHOUSE_SCOPABLE_PERMISSIONS.include?(perm.to_s)
  def self.optional_warehouse_scope?(perm) = OPTIONAL_WAREHOUSE_SCOPE_PERMISSIONS.include?(perm.to_s)

  # The scopable permissions whose scope is mandatory.
  REQUIRED_WAREHOUSE_SCOPE_PERMISSIONS = (WAREHOUSE_SCOPABLE_PERMISSIONS - OPTIONAL_WAREHOUSE_SCOPE_PERMISSIONS).freeze

  # The scope values a given permission may be assigned — every option except
  # for permissions in BRANCH_MINIMUM_SCOPE_PERMISSIONS, which exclude "self";
  # the warehouse options for an inventory permission. Single source of truth
  # for both the permission-role form and #scopes_are_valid, so the UI
  # restriction and server-side validation can never drift apart.
  def self.scope_options_for(perm)
    return WAREHOUSE_SCOPE_OPTIONS if warehouse_scopable?(perm)

    BRANCH_MINIMUM_SCOPE_PERMISSIONS.include?(perm.to_s) ? SCOPE_OPTIONS - %w[self] : SCOPE_OPTIONS
  end

  # The configured warehouse scope of an inventory permission, or nil (= no
  # warehouse at all: a missing scope never grants access).
  def warehouse_scope_for(permission)
    return nil unless self.class.warehouse_scopable?(permission) && has_permission?(permission)

    value = scope_for(permission)
    WAREHOUSE_SCOPE_OPTIONS.include?(value) ? value : nil
  end

  # { permission => scope } of every configured warehouse scope.
  def warehouse_scopes
    WAREHOUSE_SCOPABLE_PERMISSIONS.filter_map { |perm| (scope = warehouse_scope_for(perm)) && [ perm, scope ] }.to_h
  end

  # Blank → nil; anything else is kept as stored (no alias mapping: a legacy
  # value is never silently translated into a new scope).
  def self.normalize_scope(value)
    value.blank? ? nil : value.to_s
  end

  # Whether `perm` takes a branch scope (every scopable, non-inventory permission).
  def self.branch_scopable?(perm) = SCOPABLE_PERMISSIONS.include?(perm.to_s)

  # The fail-closed scope a role-type default fills in for a scopable
  # permission: the narrowest value the permission accepts.
  def self.narrowest_scope_for(perm)
    options = scope_options_for(perm)
    options.include?(SELF_SCOPE) ? SELF_SCOPE : SELECTED_BRANCHES
  end

  # Permissions that require other permissions to be meaningful.
  # Granting a permission without its dependencies creates hidden authorization gaps
  # (e.g. manage_attendance without view_attendance means the user can edit but
  # can't see what they're editing). Keys are the "action" permission; values are
  # the required "view" prerequisites.
  PERMISSION_DEPENDENCIES = {
    "manage_attendance"      => %w[view_attendance],
    "delete_attendance"      => %w[manage_attendance],
    "manage_employees"       => %w[view_employees],
    "manage_salary_profiles" => %w[view_employees],
    # Salary history is shown only within what view_payroll already shows.
    "view_salary_history"    => %w[view_payroll],
    # Salary Payment Holds are seen only within the payroll already visible.
    "view_salary_payment_holds"   => %w[view_payroll],
    "manage_salary_payment_holds" => %w[view_salary_payment_holds],
    "create_employee_requests"   => %w[view_employee_requests],
    "view_all_employee_requests" => %w[view_employee_requests],
    "review_employee_requests"   => %w[view_all_employee_requests],
    "approve_employee_requests"  => %w[view_all_employee_requests],
    "reject_employee_requests"   => %w[view_all_employee_requests],
    "request_employee_changes"   => %w[view_all_employee_requests],
    "manage_employee_insurance" => %w[view_employee_insurance],
    "view_draft_payroll"     => %w[view_payroll],
    "finalize_payroll"       => %w[view_payroll],
    "view_payroll_analytics" => %w[view_payroll],
    "view_payroll_audit_log" => %w[view_payroll],
    "create_payroll"         => %w[view_payroll],
    "regenerate_payroll"     => %w[view_payroll],
    "submit_payroll_review"  => %w[view_payroll],
    "complete_branch_review" => %w[view_payroll],
    "approve_payroll_items"  => %w[view_payroll],
    "manage_payroll_overrides" => %w[view_payroll],
    "manage_payroll_deduction_waivers" => %w[view_payroll],
    "manage_payroll_addition_cancellations" => %w[view_payroll],
    "pay_payroll"            => %w[view_payroll],
    "reopen_payroll"         => %w[view_payroll],
    "delete_payroll"         => %w[view_payroll],
    "pay_advances"           => %w[view_requests],
    "manage_adjustments"          => %w[view_adjustments],
    "approve_adjustments"         => %w[view_adjustments],
    "edit_approved_adjustments"   => %w[manage_adjustments],
    "approve_requests"       => %w[view_requests],
    "assign_shifts"          => %w[view_shifts],
    "create_till_deposit"    => %w[close_till_session],
    "view_session_totals"    => %w[view_daily_reconciliation],
    "view_reconciliation_workflow" => %w[view_daily_reconciliation],
    "view_reconciliation_insights" => %w[view_daily_reconciliation],
    "verify_daily_reconciliation" => %w[view_daily_reconciliation],
    "edit_session_totals"    => %w[view_daily_reconciliation],
    "edit_day_close_amounts" => %w[view_daily_reconciliation],
    "void_till_handover"     => %w[view_daily_reconciliation],
    "reverse_till_handover"  => %w[view_daily_reconciliation],
    "adjust_till_handover"   => %w[view_daily_reconciliation],
    "void_till_deposit"                => %w[view_daily_reconciliation],
    "correct_opening_float"            => %w[view_daily_reconciliation],
    "settle_remaining_deposit_balance"            => %w[view_daily_reconciliation],
    # Bulk "Receive Cash" settlement of shortages (Daily Reconciliation index).
    # Deliberately in no default role set — granted per role in the Role Editor.
    "receive_shortage_settlement_cash"            => %w[settle_remaining_deposit_balance],
    "view_all_employee_reconciliation_summary"    => %w[view_daily_reconciliation],
    "view_sales_transactions_verification" => %w[view_daily_reconciliation],
    "manage_sales_import"      => %w[view_sales_transactions_verification],
    "manage_bank_disputes"              => %w[view_daily_reconciliation],
    "process_till_refund"               => %w[view_daily_reconciliation],
    "manage_obligations"               => %w[view_employees],
    # Employee Data Export (admin/users#export): the exported rows are exactly
    # the Employees page's (view_employees scope); National ID needs its own
    # grant on top. Deliberately in no default role set.
    "export_employees"                 => %w[view_employees],
    "export_employee_identity"         => %w[export_employees],
    # National ID photo export (admin/users#export_id_documents): the photos
    # show the National ID number, so they need the number grant first.
    "export_employee_id_documents"     => %w[export_employee_identity],
    # Catalogue (2026-11-29): each Manage needs its own View — never
    # view_inventory (stock). Roles that already held manage_suppliers /
    # manage_products stay valid (GRANDFATHERED_DEPENDENCIES).
    "manage_warehouses"      => %w[view_warehouses],
    "manage_suppliers"       => %w[view_suppliers],
    "manage_products"        => %w[view_products],
    # Product availability per warehouse (add / configure / deactivate a product
    # in a warehouse) — always within the user's warehouse scope.
    # Each document operation needs its own document View (2026-11-29).
    "create_goods_receipts"  => %w[view_goods_receipts],
    "approve_goods_receipts" => %w[view_goods_receipts],
    "confirm_goods_receipts" => %w[view_goods_receipts],
    "void_goods_receipts"    => %w[view_goods_receipts],
    # Stock Issues: every standard operation needs the Stock Issue view —
    # never view_inventory (the product pickers are opened to these
    # operations by ProductPolicy#pick?). Quick Issue needs no other
    # permission.
    "create_stock_issues"    => %w[view_stock_issues],
    "approve_stock_issues"   => %w[view_stock_issues],
    "confirm_stock_issues"   => %w[view_stock_issues],
    "cancel_stock_issues"    => %w[view_stock_issues],
    "void_stock_issues"      => %w[view_stock_issues],

    "manage_stock_transfers" => %w[view_stock_transfers],
    # Stock Transfers: every operation needs the Stock Transfer view — never
    # view_inventory and never manage_stock_transfers, so approval can be
    # granted on its own.
    "create_stock_transfers"       => %w[view_stock_transfers],
    "approve_stock_transfers"      => %w[view_stock_transfers],
    # DEC-1: approving one's own transfer is a capability of its own, on top of approving.
    "self_approve_stock_transfers" => %w[approve_stock_transfers],
    "edit_pending_stock_transfers" => %w[view_stock_transfers],
    "reject_stock_transfers"       => %w[view_stock_transfers],
    "cancel_stock_transfers"       => %w[view_stock_transfers],
    # Transit workflow (Stock Transfer redesign): dispatch = source side,
    # receive = destination side, resolve = discrepancies (both ends).
    "dispatch_stock_transfers"             => %w[view_stock_transfers],
    "receive_stock_transfers"              => %w[view_stock_transfers],
    "resolve_stock_transfer_discrepancies" => %w[view_stock_transfers],
    "create_purchase_requests" => %w[view_purchase_requests],
    "approve_purchase_requests" => %w[view_purchase_requests],
    "manage_purchase_request_advances"  => %w[view_purchase_requests],
    "confirm_purchase_request_advances" => %w[view_purchase_requests],
    "manage_stock_counts"    => %w[view_stock_count_reports],
    "post_stock_counts"      => %w[view_stock_count_reports],
    "manage_evaluation_templates" => %w[view_performance_dashboard],
    "create_observations"         => %w[view_notes],
    "manage_reviews"              => %w[view_monthly_reviews],
    "finalize_reviews"            => %w[view_monthly_reviews manage_reviews],
    "create_expenses"             => %w[view_expenses],
    "edit_expenses"               => %w[view_expenses],
    "approve_expenses"            => %w[view_expenses],
    "record_expense_payments"     => %w[view_expenses],
    "manage_expense_categories"   => %w[view_expenses],
    "manage_expense_types"        => %w[view_expenses],
    "manage_expense_tags"         => %w[view_expenses],
    "manage_recurring_expenses"   => %w[view_expenses],
    "manage_pos_import"           => %w[view_pos_import],
    "manage_employee_balances"    => %w[view_employee_balances],
    "create_balance_requests"     => %w[view_employee_balances],
    "approve_balance_requests"    => %w[view_employee_balances],
    "import_bank_statement"       => %w[view_deposit_verification],
    "verify_deposits"             => %w[view_deposit_verification],
    "manual_match_deposits"       => %w[verify_deposits],
    "ignore_deposits"              => %w[verify_deposits],
    "delete_import"               => %w[import_bank_statement],
    "create_towel_transfers"      => %w[view_towel_balances],
    "confirm_towel_receipt"       => %w[view_towel_balances],
    "adjust_towel_balances"       => %w[view_towel_balances],
    "manage_laundry_cost_settings"       => %w[view_laundry_cost_reports]
  }.freeze

  # Prerequisites added to an EXISTING permission (Stock Issue authorization:
  # approve / confirm used to need view_inventory, now view_stock_issues).
  # A saved role that already held the permission before stays valid and
  # editable without the new prerequisite (its data is never rewritten); the
  # prerequisite applies when the permission is newly added to a role.
  GRANDFATHERED_DEPENDENCIES = {
    "approve_stock_issues" => %w[view_stock_issues],
    "confirm_stock_issues" => %w[view_stock_issues],
    # Catalogue separation (2026-11-29): used to need view_inventory.
    "manage_products"      => %w[view_products],
    "manage_suppliers"     => %w[view_suppliers]
  }.freeze

  # Reverse index: given a permission, which permissions depend on it?
  PERMISSION_DEPENDENTS = PERMISSION_DEPENDENCIES
    .each_with_object(Hash.new { |h, k| h[k] = [] }) do |(perm, deps), index|
      deps.each { |dep| index[dep] << perm }
    end.freeze

  before_validation do
    # Auto-fill default permissions when a role_type is set and no permissions
    # have been explicitly chosen (new role creation convenience) — never the
    # warehouse-scoped inventory ones (I6): each needs a warehouse scope only
    # the user can choose, so an implicit fill would add a permission they
    # never saw and could not save. Role Edit's "Apply defaults" ticks them
    # visibly, with their scope rows.
    if role_type.present? && Array(permissions).reject(&:blank?).empty?
      self.permissions = DEFAULT_PERMISSIONS_BY_ROLE_TYPE.fetch(role_type, []) - REQUIRED_WAREHOUSE_SCOPE_PERMISSIONS
      # Every scopable default gets an explicit, narrowest scope (own records,
      # or an empty Selected Branches list) — never a broader implicit one.
      # The administrator widens it deliberately in Role Edit.
      self.permission_scopes = (permission_scopes || {}).merge(
        (permissions & SCOPABLE_PERMISSIONS).index_with { |perm| self.class.narrowest_scope_for(perm) }
      ) { |_perm, existing, _default| existing.presence || _default }
    end

    # A retired permission is never kept: dropped on every save, with its
    # scope value (the select below), whoever saves and whatever is submitted.
    self.permissions      = Array(permissions).reject(&:blank?).uniq - RETIRED_PERMISSIONS
    self.permission_scopes = (permission_scopes || {})
      .select { |k, _| has_permission?(k) }
      .transform_values { |v| self.class.normalize_scope(v) }
      .compact
  end

  validates :name, presence: true,
                   uniqueness: { scope: :business_id, case_sensitive: false },
                   length: { maximum: 80 }
  validates :role_type, inclusion: { in: ROLE_TYPES }, allow_blank: true
  validates :business, presence: true
  validate  :permissions_are_valid
  validate  :scopes_are_valid
  validate  :warehouse_scopes_present
  validate  :branch_scopes_present
  validate  :dependencies_satisfied

  scope :ordered, -> { order(:name) }

  # A retired key still stored on a not-yet-cleaned role grants nothing.
  def has_permission?(perm)
    !RETIRED_PERMISSIONS.include?(perm.to_s) && permissions.include?(perm.to_s)
  end

  # Returns the explicitly configured scope for a permission, or nil if none is set.
  # nil means "no override — fall back to the caller's hierarchy-based default."
  # This is intentionally not defaulted to business_wide: callers must handle nil
  # explicitly so that unconfigured permissions never silently grant broader access
  # than intended.
  # Returns the full set of permissions that must accompany `permission`.
  def required_permissions_for(permission)
    PERMISSION_DEPENDENCIES.fetch(permission.to_s, [])
  end

  def scope_for(permission)
    self.class.normalize_scope((permission_scopes || {})[permission.to_s].presence)
  end

  def user_count
    users.size
  end

  def permission_count
    permissions.size
  end

  private

  def permissions_are_valid
    invalid = Array(permissions) - ALL_PERMISSIONS
    errors.add(:permissions, "contains invalid values: #{invalid.join(', ')}") if invalid.any?
  end

  def dependencies_satisfied
    previously = persisted? ? Array(attribute_in_database(:permissions)) : []
    Array(permissions).each do |perm|
      missing = PERMISSION_DEPENDENCIES.fetch(perm, []) - permissions
      missing -= GRANDFATHERED_DEPENDENCIES.fetch(perm, []) if previously.include?(perm)
      missing.each do |dep|
        errors.add(
          :permissions,
          "'#{perm}' requires '#{dep}' — please enable '#{dep}' as well",
          permissions: [ perm ] # Role Edit shows it on the row (message unchanged)
        )
      end
    end
  end

  def scopes_are_valid
    return unless permission_scopes.is_a?(Hash)

    permission_scopes.each do |perm, scope_val|
      next if scope_val.blank?
      unless self.class.scope_options_for(perm).include?(scope_val.to_s)
        errors.add(:permission_scopes, "invalid scope '#{scope_val}' for #{perm}", permissions: [ perm ])
        next
      end
    end
  end

  # Every scopable (branch-scoped) permission the role holds needs an explicit,
  # valid branch scope — there is no implicit default any more (2026-12-06).
  # An invalid value is reported by #scopes_are_valid; this names the missing.
  def branch_scopes_present
    missing = (Array(permissions) & SCOPABLE_PERMISSIONS).reject { |perm| scope_for(perm) }
    return if missing.empty?

    labels = missing.map { |perm| I18n.t("admin.permission_roles.permissions.#{perm}", default: perm) }
    errors.add(:permission_scopes, I18n.t("admin.permission_roles.errors.branch_scope.required", permissions: labels.join(", ")),
               permissions: missing)
  end

  # Every warehouse-scopable inventory permission the role holds needs an
  # explicit warehouse scope — a role is never saved with one missing — except
  # the optional ones (OPTIONAL_WAREHOUSE_SCOPE_PERMISSIONS).
  def warehouse_scopes_present
    missing = (Array(permissions) & REQUIRED_WAREHOUSE_SCOPE_PERMISSIONS).reject { |perm| warehouse_scope_for(perm) }
    return if missing.empty?

    labels = missing.map { |perm| I18n.t("admin.permission_roles.permissions.#{perm}", default: perm) }
    errors.add(:permission_scopes, I18n.t("admin.permission_roles.errors.warehouse_scope.required", permissions: labels.join(", ")),
               permissions: missing) # the affected rows, for Role Edit (message unchanged)
  end
end
