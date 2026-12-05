module Finance
  module Reports
    # Per-branch profit for one month:
    #
    #   Net = Revenue − Payroll − Inventory Consumption − Branch Expenses
    #
    # Revenue       : SUM(TillSessionAmount.net_amount) for verified Daily
    #                 Reconciliations in the month — see Finance::Reports::VerifiedRevenue,
    #                 the single source of truth for revenue across the Finance module.
    # Payroll       : gross salary (base + overtime + bonuses) of every PayrollEntry
    #                 in the business's payroll period for the month, attributed to
    #                 the branch(es) the employee actually worked during that period —
    #                 see #payroll_costs for why this can't be read off the period
    #                 itself (PayrollPeriod is business-wide, not branch-scoped).
    # Inventory     : cost of consumption — OUT/stock_issue movements attributed to
    #                 the branch (quantity × unit_cost), NOT purchases
    # Branch Expenses: approved+paid expenses for the branch in the month, PLUS the
    #                 branch's allocated share of shared expenses, PLUS the standard
    #                 laundry/towel cost the branch was charged for the month — see
    #                 #laundry_costs.
    #
    # All sources are computed in grouped queries keyed by branch_id, so the whole
    # report is a handful of queries regardless of branch count.
    #
    # Branch rows are Sales branches only: revenue only ever comes from
    # verified Daily Reconciliations, which only sales branches run. Same
    # branch_type field and "sales" value Daily Reconciliation's own branch
    # scoping already uses (see Finance::DailyReconciliationsController#sales_branches).
    # Every ACTIVE Sales branch has a row; an INACTIVE one has a row only for a
    # month with figures (revenue or any cost) — its money never disappears
    # from the totals, and a closed branch with nothing in the month is not
    # listed.
    #
    # Non-Sales branches (laundry, warehouse, headquarters, maintenance,
    # other) never get a row. Their INVENTORY consumption — attributed to them,
    # so never Unallocated — is shown once on the consolidated "Non-Sales
    # Operational Branches" line (Table#non_sales; ExpenseSources#
    # non_sales_inventory_cost), outside the branch rows so no ranking, chart,
    # insight or branch filter ever treats it as a branch, and counted once in
    # the totals. Their payroll, direct and allocated expenses stay out of this
    # report (unchanged business rule). Laundry note: Sales branches carry the
    # STANDARD laundry charge in their expenses; the laundry's ACTUAL material
    # consumption (Stock Issues attributed to the laundry branch) is on the
    # non-Sales line — two different figures, both shown.
    #
    # The five cost sources themselves (payroll/inventory/direct/allocated/
    # laundry) live in Finance::Reports::ExpenseSources — the single place
    # that computes them, also consumed by Finance::Reports::ExpenseDetails
    # for its per-employee/per-product/per-expense breakdown. See that class
    # for the query-level reasoning behind each figure.
    #
    # Unallocated: business-level costs attributed to no branch — floating
    # employees' gross salary, approved unallocated expenses (their employer
    # insurance; ExpenseSources#unallocated_payroll_cost / #unallocated_expenses)
    # and inventory consumed from a central warehouse
    # (ExpenseSources#unallocated_inventory_cost — never attributed to a branch).
    # They are on no branch row: Table#unallocated carries them as their own line
    # and the totals include them once (branch rows 50,000 + 40,000 + 30,000 and
    # 5,000 unallocated → total 125,000). Their payroll part is shown only with
    # business-wide payroll access (unallocated_payroll) — floating employees
    # belong to no branch scope.
    #
    # payroll_branch_ids (Finance::PayrollCostAccess#branch_ids) limits whose
    # payroll cost is shown: for any other branch, payroll and net (which
    # would reveal it) are nil, and so are the payroll and net totals unless
    # every row shows them. nil (the default) = every branch; the figures
    # themselves are computed exactly the same either way.
    class BranchProfitability
      # Columns the consolidated non-Sales line does not carry (see #non_sales_row).
      NON_SALES_EXCLUDED = %i[revenue payroll expenses].freeze

      # unallocated_payroll: whether the floating employees' salary may be shown
      # (Finance::PayrollCostAccess#unallocated?); unrestricted by default when
      # payroll_branch_ids is (console, jobs, specs).
      def initialize(business, year:, month:, payroll_branch_ids: nil, unallocated_payroll: payroll_branch_ids.nil?)
        @business = business
        @year     = year
        @month    = month
        @start    = Date.new(year, month, 1)
        @end      = @start.end_of_month
        @payroll_branch_ids = payroll_branch_ids
        @unallocated_payroll = unallocated_payroll
      end

      def call
        branches = sales_branches

        rows = branches.map do |branch|
          revenue   = revenues[branch.id]   || 0
          payroll   = payroll_costs[branch.id] || 0
          inventory = inventory_costs[branch.id] || 0
          expenses  = (direct_expenses[branch.id] || 0) + (allocated_expenses[branch.id] || 0) + (laundry_costs[branch.id] || 0)
          shown     = payroll_shown?(branch.id)

          { branch:    branch.name,
            revenue:   revenue,
            payroll:   shown ? payroll : nil,
            inventory: inventory,
            expenses:  expenses,
            net:       shown ? revenue - payroll - inventory - expenses : nil }
        end

        unallocated = unallocated_row
        non_sales   = non_sales_row
        summed      = rows + [ unallocated, non_sales ].compact

        Table.new(
          title:   I18n.t("finance.reports.titles.branch_profitability"),
          columns: [
            Column.new(key: :branch,    label: I18n.t("finance.expenses.branch"), money: false),
            Column.new(key: :revenue,   label: I18n.t("finance.reports.revenue"), money: true),
            Column.new(key: :payroll,   label: I18n.t("finance.reports.payroll_cost"), money: true),
            Column.new(key: :inventory, label: I18n.t("finance.reports.inventory_cost"), money: true),
            Column.new(key: :expenses,  label: I18n.t("finance.reports.branch_expenses"), money: true),
            Column.new(key: :net,       label: I18n.t("finance.reports.net_profit"), money: true)
          ],
          rows:        rows,
          unallocated: unallocated,
          non_sales:   non_sales,
          totals:      %i[revenue payroll inventory expenses net].index_with do |k|
            summed.any? { |r| r[k].nil? } ? nil : summed.sum { |r| r[k] }
          end
        )
      end

      private

      def payroll_shown?(branch_id) = @payroll_branch_ids.nil? || @payroll_branch_ids.include?(branch_id)

      # nil when there is no unallocated cost (the report is then exactly as before).
      # Active Sales branches, plus inactive Sales branches with figures this month.
      def sales_branches
        @business.branches.where(branch_type: "sales").order(:name).select do |branch|
          branch.active? || figures_in_month?(branch.id)
        end
      end

      def figures_in_month?(branch_id)
        [ revenues, payroll_costs, inventory_costs, direct_expenses, allocated_expenses, laundry_costs ]
          .any? { |figures| (figures[branch_id] || 0).nonzero? }
      end

      # The consolidated non-Sales line: inventory consumption only. Revenue,
      # payroll and expenses are not part of it (NON_SALES_EXCLUDED, shown as
      # "—"); they are 0 here so the totals stay exact. nil when there is none.
      def non_sales_row
        inventory = sources.non_sales_inventory_cost
        return nil if inventory.zero?

        { branch:    I18n.t("finance.reports.non_sales_operational"),
          revenue:   0,
          payroll:   0,
          inventory: inventory,
          expenses:  0,
          net:       -inventory,
          excluded:  NON_SALES_EXCLUDED }
      end

      def unallocated_row
        payroll   = sources.unallocated_payroll_cost
        expenses  = sources.unallocated_expenses
        inventory = sources.unallocated_inventory_cost
        return nil if payroll.zero? && expenses.zero? && inventory.zero?

        shown = @unallocated_payroll || payroll.zero? # nothing to withhold without a floating salary
        { branch:    I18n.t("finance.reports.unallocated"),
          revenue:   0,
          payroll:   shown ? payroll : nil,
          inventory: inventory,
          expenses:  expenses,
          net:       shown ? -(payroll + inventory + expenses) : nil }
      end

      def revenues
        @revenues ||= Finance::Reports::VerifiedRevenue.new(@business, from: @start, to: @end).by_branch
      end

      def sources
        @sources ||= Finance::Reports::ExpenseSources.new(@business, year: @year, month: @month)
      end

      def payroll_costs   = sources.payroll_costs
      def inventory_costs = sources.inventory_costs
      def direct_expenses = sources.direct_expenses
      def allocated_expenses = sources.allocated_expenses
      def laundry_costs   = sources.laundry_costs
    end
  end
end
