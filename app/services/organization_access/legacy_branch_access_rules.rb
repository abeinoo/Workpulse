module OrganizationAccess
  # REPORTING / CHARACTERIZATION ONLY — never an authorization path.
  #
  # A frozen copy of the branch-access rules that were in force before the
  # 2026-12-06 redesign (main at 7ad028ab), used by the legacy branch-scope
  # report (LegacyBranchScopeMigration) to state what each role holder could
  # ACTUALLY reach under the old code. No policy, BranchAccess, EmployeeScope,
  # BranchScope or controller may call it (pinned by
  # spec/architecture/organization_access_membership_boundary_spec.rb).
  #
  # Pure: it receives every input as plain data and makes no query.
  #
  #   Holder  — the facts about one role holder:
  #     managed_ids       branches where they were branches.branch_manager_id
  #     area_ids          branches where they were branches.area_manager_id
  #     shift_branch_ids  branches of their assignments active on the calendar
  #                       day (old BranchMembership.current_branch_ids)
  #     history           [{ branch_id:, effective_from:, effective_to: }] of
  #                       every assignment (MembershipProvider.assignment_branch_history)
  #   Context — the business: branch_ids, and area_manager_by_branch
  #             ({ branch_id => area_manager_id }) for the shift-area rule.
  #
  # Old rules reproduced (file:line on main 7ad028ab):
  #   * Laundry (towel transfers / adjustments / batches; Laundry::BaseController
  #     #assignable_branches; BranchScope include_shift_assignments: true —
  #     towel_transfer_policy.rb:33,45, towel_adjustment_policy.rb:19,
  #     laundry_batch_policy.rb:47, laundry/base_controller.rb:37-38):
  #     branch = managed + today's assignment branches; area = area-managed +
  #     every branch sharing an area manager with those assignment branches;
  #     unset = managed + area (the default never added shift branches).
  #   * Daily Reconciliation (daily_reconciliation_policy.rb:52-74,
  #     daily_reconciliations_controller.rb:1855-1869): unset = EVERY
  #     reconciliation (fail-open); business = all; branch/area = managed /
  #     area ids, and when those are empty: ONLY the reconciliations whose
  #     branch AND business date are covered by one of the user's own
  #     assignments (own shift days).
  #   * Remaining deposit balances / bank disputes
  #     (remaining_deposit_balance_policy.rb:14-21, bank_dispute_policy.rb:46-52):
  #     the first configured of (settle_remaining_deposit_balance |
  #     manage_bank_disputes, view_daily_reconciliation); unset, OR a resolved
  #     branch list that is empty = EVERY record (fail-open).
  #   * Everything else (branch_scope.rb / employee_scope.rb): unset = managed
  #     + area-managed; branch = managed; area = area-managed; self = none;
  #     business = all. In checks that listed several permissions, the first
  #     one with a configured scope decided (FALL_THROUGH).
  #   * NO_EFFECT: permissions whose scope no old code read at all.
  module LegacyBranchAccessRules
    Holder  = Data.define(:user_id, :managed_ids, :area_ids, :shift_branch_ids, :history)
    Context = Data.define(:branch_ids, :area_manager_by_branch)

    # kind: :all | :all_fail_open | :branches | :own_shift_days | :no_effect
    # branch_ids: for :branches; own_days: history intervals for :own_shift_days
    Reach = Data.define(:kind, :branch_ids, :own_days, :reason) do
      def all? = kind == :all || kind == :all_fail_open
    end

    LAUNDRY_SHIFT = %w[view_towel_balances create_towel_transfers confirm_towel_receipt adjust_towel_balances
                       manage_laundry_batches].freeze
    RECONCILIATION = %w[view_daily_reconciliation].freeze
    FAIL_OPEN_LISTS = {
      "settle_remaining_deposit_balance" => %w[settle_remaining_deposit_balance view_daily_reconciliation],
      "manage_bank_disputes"             => %w[manage_bank_disputes view_daily_reconciliation]
    }.freeze

    # The permission lists old checks used, most specific first (extracted
    # from main: for_permissions / *_within_scope? / branches_writable? /
    # scope_for(a) || scope_for(b) call sites).
    FALL_THROUGH = {
      "approve_requests"          => %w[approve_requests view_requests view_employees],
      "pay_advances"              => %w[pay_advances view_requests view_employees],
      "manage_adjustments"        => %w[manage_adjustments view_adjustments view_employees],
      "assign_shifts"             => %w[assign_shifts view_shifts view_employees],
      "manage_attendance"         => %w[manage_attendance view_attendance view_employees],
      "manage_employees"          => %w[manage_employees view_employees],
      "manage_employee_insurance" => %w[manage_employee_insurance view_employee_insurance],
      "create_expenses"           => %w[create_expenses view_expenses],
      "edit_expenses"             => %w[edit_expenses view_expenses],
      "view_notes"                => %w[view_notes create_observations],
      "create_observations"       => %w[create_observations view_notes view_performance_dashboard],
      "create_towel_transfers"    => %w[create_towel_transfers view_towel_balances],
      "confirm_towel_receipt"     => %w[confirm_towel_receipt view_towel_balances],
      "adjust_towel_balances"     => %w[adjust_towel_balances view_towel_balances],
      "manage_laundry_batches"    => %w[manage_laundry_batches view_towel_balances]
    }.freeze

    NO_EFFECT = %w[edit_session_totals verify_daily_reconciliation void_till_deposit void_till_handover adjust_till_handover
                   reverse_till_handover edit_day_close_amounts view_all_employee_reconciliation_summary
                   view_sales_transactions_verification manage_sales_import manage_pos_import view_pos_import verify_deposits
                   manual_match_deposits record_expense_payments manage_payroll_overrides manage_payroll_deduction_waivers
                   view_payroll_analytics manage_reviews finalize_reviews delete_attendance].freeze

    OLD_ALIASES = { "self_only" => "self", "branch_only" => "branch", "business_wide" => "business" }.freeze

    module_function

    # The old reach of `permission` for one holder of a role whose stored
    # scopes are `scopes` ({ permission => value }, as saved before the redesign).
    def reach(permission, scopes:, holder:, context:)
      permission = permission.to_s
      return Reach.new(kind: :no_effect, branch_ids: [], own_days: [], reason: "scope not read by any old check") if NO_EFFECT.include?(permission)

      list   = FAIL_OPEN_LISTS[permission] || FALL_THROUGH[permission] || [ permission ]
      source = list.find { |perm| old_scope(scopes, perm) }
      scope  = source && old_scope(scopes, source)
      via    = source && source != permission ? " (via #{source})" : ""

      if FAIL_OPEN_LISTS.key?(permission)
        fail_open_list(scope, via, holder, context)
      elsif RECONCILIATION.include?(permission)
        reconciliation(scope, holder, context)
      else
        standard(scope, via, holder, context, shift: LAUNDRY_SHIFT.include?(permission))
      end
    end

    def old_scope(scopes, permission)
      value = scopes.to_h[permission.to_s].presence
      value && OLD_ALIASES.fetch(value.to_s, value.to_s)
    end

    def fail_open_list(scope, via, holder, context)
      return Reach.new(kind: :all_fail_open, branch_ids: context.branch_ids, own_days: [], reason: "no scope set — every record (fail-open)") if scope.nil?
      return Reach.new(kind: :all, branch_ids: context.branch_ids, own_days: [], reason: "business#{via}") if scope == "business"

      ids = managed_or_area(scope, holder)
      if ids.empty?
        Reach.new(kind: :all_fail_open, branch_ids: context.branch_ids, own_days: [], reason: "#{scope}#{via} resolved to no branch — every record (fail-open)")
      else
        Reach.new(kind: :branches, branch_ids: ids, own_days: [], reason: "#{scope}#{via}: managed branches")
      end
    end

    def reconciliation(scope, holder, context)
      return Reach.new(kind: :all_fail_open, branch_ids: context.branch_ids, own_days: [], reason: "no scope set — every reconciliation (fail-open)") if scope.nil?
      return Reach.new(kind: :all, branch_ids: context.branch_ids, own_days: [], reason: "business") if scope == "business"

      ids = managed_or_area(scope, holder)
      return Reach.new(kind: :branches, branch_ids: ids, own_days: [], reason: "#{scope}: managed branches") if ids.any?

      own = holder.history.select { |row| context.branch_ids.include?(row[:branch_id]) }
      Reach.new(kind: :own_shift_days, branch_ids: own.map { _1[:branch_id] }.uniq.sort, own_days: own,
                reason: "#{scope} with no managed branch — own shift days only (branch and date)")
    end

    def standard(scope, via, holder, context, shift:)
      case scope
      when "business" then return Reach.new(kind: :all, branch_ids: context.branch_ids, own_days: [], reason: "business#{via}")
      when "self"     then return Reach.new(kind: :branches, branch_ids: [], own_days: [], reason: "self#{via} — own records only")
      end

      ids, reason =
        case scope
        when nil      then [ (holder.managed_ids + holder.area_ids), "no scope set — managed + area-managed branches" ]
        when "branch" then [ holder.managed_ids + (shift ? holder.shift_branch_ids : []),
                             "branch#{via}: managed#{' + today\'s shift branches' if shift}" ]
        when "area"   then [ holder.area_ids + (shift ? shift_area_ids(holder, context) : []),
                             "area#{via}: area-managed#{' + area of today\'s shift branches' if shift}" ]
        else               [ (holder.managed_ids + holder.area_ids), "unrecognised value '#{scope}' — old default: managed + area-managed" ]
        end
      Reach.new(kind: :branches, branch_ids: (ids & context.branch_ids).uniq.sort, own_days: [], reason: reason)
    end

    # Old BranchScope#for_scope: branch / area by assignment, self none, and an
    # unrecognised value fell back to default_ids (managed + area-managed).
    def managed_or_area(scope, holder)
      case scope
      when "branch" then holder.managed_ids
      when "area"   then holder.area_ids
      when "self"   then []
      else (holder.managed_ids + holder.area_ids).uniq
      end
    end

    # Every business branch sharing an area manager with a branch the holder
    # is assigned to today (old BranchScope#shift_assignment_area_branch_ids).
    def shift_area_ids(holder, context)
      managers = holder.shift_branch_ids.filter_map { context.area_manager_by_branch[_1] }.uniq
      return [] if managers.empty?

      context.area_manager_by_branch.select { |_branch, manager| managers.include?(manager) }.keys
    end
  end
end
