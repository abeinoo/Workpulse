require "rails_helper"

# Organization & Access outbound boundary (Batch W; module-boundaries.md §12.1,
# §12.2 "OA → FS/IP/AP", §14.2 #10; next-pilot-selection.md §28). Organization &
# Access is the top of the graph: it must not write downstream domains' data.
#
# Rules:
# 1. Warehouse access (Inventory & Purchasing: WarehouseAssignment, the
#    warehouse_assignments / assigned_warehouses associations, the ids writer)
#    is named only by Inventory & Purchasing code and the classified User lines;
#    the employee form reaches it only through the Organization & Access
#    contract OrganizationAccess::UserWarehouseAccess, implemented by Inventory
#    & Purchasing (Inventory::UserWarehouseAssignments) and wired in
#    config/initializers/user_warehouse_access.rb.
# 2. The inverse associations Business, Branch and User hold into other domains
#    are classified, per owning domain, and frozen: adding or removing one is an
#    architectural decision (they are lifecycle / read-traversal exceptions —
#    target: the owning domains, §12.2).
# 3. WorkspaceHelper is the UI shell's navigation registry (infrastructure): it
#    names other domains' models only as policy(Model) gates — never a query or
#    a write.
#
# Not guarded: the form's HTTP parameter name assigned_warehouse_ids, the
# account-tier entry in UserPolicy::ACCOUNT_ATTRIBUTES, route helpers, i18n keys.
module ArchitectureSpecs
  module OrganizationAccessOutboundBoundary
    module_function

    # The retired employee-level warehouse access system (2026-11-27). No
    # application code may name it again: inventory warehouse access comes only
    # from the explicit warehouse scopes on role permissions.
    WAREHOUSE_ACCESS = /
      \bWarehouseAssignment\b
      | \bwarehouse_assignments\b
      | \bassigned_warehouses\b
      | \bUserWarehouseAssignments\b
      | \bUserWarehouseAccess\b
      | assigned_warehouse_ids
    /x

    # The one remaining mention: the deletion guard reads the retired table by
    # name until the prepared drop migration is applied.
    INVENTORY_FILES = {
      "app/services/inventory/warehouse_manager.rb" => "IP: warehouse deletion guard on the retired table until it is dropped"
    }.freeze

    # Owning domain of every model an Organization & Access model associates
    # with (module-boundaries.md §10).
    DOMAIN_OF = {
      organization_access: %w[Branch User PermissionRole AccountInvitation],
      workforce: %w[Shift ShiftAssignment EmployeeRequest Department JobTitle EvaluationTemplate PerformanceReview
                    PerformanceObservation EmployeeInsuranceProfile],
      attendance_payroll: %w[AttendanceRecord PayrollPeriod PayrollEntry SalaryProfile Advance EmployeeObligation
                             BiometricDevice BiometricPunchLog],
      inventory_purchasing: %w[Warehouse Supplier Brand ProductCategory Product
                               GoodsReceipt PurchaseRequest StockIssue StockIssueImportBatch StockTransfer StockAdjustment
                               StockCount InventoryMovement TowelType TowelLedgerEntry TowelTransfer TowelAdjustment
                               LaundryBatch LaundryStandardCostRate Service],
      finance_sales: %w[Expense ExpenseAllocation ExpenseCategory ExpenseType ExpenseTag RecurringExpense BalanceRequest
                        CustodyAccount CustodyTransaction BranchRevenue SalesImport PosImport PosTransaction PosTerminal
                        BankStatement]
    }.flat_map { |domain, models| models.map { |model| [ model, domain ] } }.to_h.freeze

    # Classified inverse associations into other domains (frozen). Business is
    # the tenancy root (dependent: rules, business-scoped traversal); Branch and
    # User associations are lifecycle (restrict / destroy) and read traversal.
    INVERSE_ASSOCIATIONS = {
      "Business" => {
        workforce: %i[shifts departments job_titles evaluation_templates performance_reviews performance_observations
                      employee_insurance_profiles],
        attendance_payroll: %i[employee_obligations payroll_periods biometric_devices biometric_punch_logs],
        inventory_purchasing: %i[warehouses suppliers brands product_categories products goods_receipts purchase_requests
                                 stock_issues stock_transfers stock_adjustments stock_counts inventory_movements
                                 stock_issue_import_batches towel_types towel_ledger_entries towel_transfers laundry_batches
                                 towel_adjustments services laundry_standard_cost_rates],
        finance_sales: %i[expense_categories expense_types expense_tags expenses balance_requests recurring_expenses
                          custody_accounts custody_transactions branch_revenues sales_imports pos_imports pos_terminals
                          bank_statements]
      },
      "Branch" => {
        workforce: %i[shift_assignments],
        attendance_payroll: %i[attendance_records payroll_periods],
        inventory_purchasing: %i[towel_ledger_entries outgoing_towel_transfers incoming_towel_transfers
                                 laundry_batches],
        finance_sales: %i[expenses expense_allocations recurring_expenses custody_accounts branch_revenues pos_transactions
                          pos_terminals]
      },
      "User" => {
        workforce: %i[shift_assignments employee_requests employee_insurance_profile performance_reviews performance_observations],
        attendance_payroll: %i[salary_profiles active_salary_profile attendance_records advances payroll_entries employee_obligations],
        finance_sales: %i[custody_accounts]
      }
    }.freeze

    WORKSPACE_HELPER   = "app/helpers/workspace_helper.rb".freeze
    WORKSPACE_OWN      = %w[WorkspaceHelper Workspace Section Struct].freeze
    # Workspace-level access gates the registry reads (permission-name lists the
    # domains' base controllers also check) — read-only, no model involved.
    WORKSPACE_GATES    = %w[Finance::BaseController::FINANCE_PERMISSIONS Laundry::BaseController::LAUNDRY_PERMISSIONS].freeze

    def workspace_offending_lines(lines)
      lines.filter_map do |line, number|
        stripped  = WORKSPACE_GATES.reduce(line.gsub(/policy\([A-Z][\w:]*\)/, "policy(X)")) { |l, gate| l.gsub(gate, "GATE") }
        constants = stripped.scan(/\b[A-Z][A-Za-z]+(?:::[A-Z][A-Za-z]+)*\b/) - WORKSPACE_OWN - %w[X GATE]
        [ number, line.strip ] if constants.any?
      end
    end

    def source_files(root = "{app,lib}")
      Dir.glob(Rails.root.join("#{root}/**/*.{rb,erb,rake}")).map { |f| f.delete_prefix("#{Rails.root}/") }.sort
    end

    # Code only: full-line comments and ERB comments dropped, string contents
    # blanked, trailing comments removed.
    def code_lines(path)
      source = File.read(Rails.root.join(path))
      source = source.gsub(/<%#.*?%>/m) { |c| "\n" * c.count("\n") } if path.end_with?(".erb")
      source.each_line.with_index(1)
            .reject { |line, _| line.lstrip.start_with?("#") }
            .map { |line, number| [ line.gsub(/"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'/, '""').sub(/\s#\s.*$/, ""), number ] }
    end

    def matches_in(path, pattern)
      code_lines(path).filter_map { |line, number| "#{path}:#{number}: #{line.strip}" if line.match?(pattern) }
    end

    def outbound_associations(model)
      model.constantize.reflect_on_all_associations
           .select { |a| %i[has_many has_one].include?(a.macro) && !a.class_name.start_with?("ActiveStorage") }
    end
  end
end

RSpec.describe "Architecture: Organization & Access does not write downstream data" do
  boundary = ArchitectureSpecs::OrganizationAccessOutboundBoundary

  describe "retired employee warehouse access (2026-11-27)" do
    it "is named by no application code (one classified deletion guard until the table is dropped)" do
      offending = (boundary.source_files + boundary.source_files("config"))
                  .reject { |path| boundary::INVENTORY_FILES.key?(path) }
                  .flat_map { |path| boundary.matches_in(path, boundary::WAREHOUSE_ACCESS) }
      expect(offending).to be_empty, "Employee warehouse assignments are retired:\n#{offending.join("\n")}"
    end

    it "keeps the classified exception tight" do
      stale = boundary::INVENTORY_FILES.keys.reject { |path| boundary.matches_in(path, boundary::WAREHOUSE_ACCESS).any? }
      expect(stale).to be_empty, "Remove from the allow-list: #{stale.join(', ')}"
    end
  end

  # Warehouse Architecture PR 3: a sales branch's warehouse is provisioned
  # through the Organization & Access contract OrganizationAccess::BranchProvisioning,
  # implemented by Inventory & Purchasing (Inventory::BranchWarehouseProvisioning)
  # and wired in config/initializers/organization_access_branch_provisioning.rb.
  # Locations redesign: a Location's optional associated warehouse is reached
  # only through the Organization & Access contract
  # OrganizationAccess::LocationWarehouse, implemented by Inventory &
  # Purchasing (Inventory::LocationWarehouseAssociation) and wired in
  # config/initializers/organization_access_location_warehouse.rb.
  describe "location warehouse association (Inventory & Purchasing)" do
    contract = "app/services/organization_access/location_warehouse.rb"
    root     = "config/initializers/organization_access_location_warehouse.rb"
    impl     = "app/services/inventory/location_warehouse_association.rb"
    inventory_reference = /\bInventory::|\bWarehouse\w*\b|\bwarehouses?\b|\bassociated_branch_id\b/

    it "the contract names nothing from Inventory & Purchasing; the implementation is the registered handler" do
      expect(boundary.matches_in(contract, inventory_reference)).to be_empty
      expect(boundary.matches_in(root, /OrganizationAccess::LocationWarehouse\.register\(Inventory::LocationWarehouseAssociation\)/)).to be_present
      expect(OrganizationAccess::LocationWarehouse.handler).to equal(Inventory::LocationWarehouseAssociation)
    end

    it "only Inventory & Purchasing writes the association column" do
      writers = boundary.source_files.reject { |file| file == impl }
                        .flat_map { |file| boundary.matches_in(file, /associated_branch_id\s*=(?!=)|\b(?:update\w*|assign_attributes|insert\w*|upsert\w*|create!?|new)\(.*associated_branch(?:_id)?:/) }
      expect(writers).to be_empty, "Write the association only through Inventory::LocationWarehouseAssociation:\n#{writers.join("\n")}"
    end

    {
      "associate!"  => %w[app/services/organization_access/create_branch.rb app/services/organization_access/update_branch.rb],
      "creatable_by?" => %w[app/controllers/admin/branches_controller.rb],
      "creation_blocker_for" => %w[app/controllers/admin/branches_controller.rb],
      "blocker_for" => %w[app/services/organization_access/delete_branch.rb]
    }.each do |operation, expected|
      it "only #{expected.map { |f| File.basename(f, '.rb') }.join(', ')} invoke the contract's #{operation}" do
        invocation = /\bLocationWarehouse\.#{Regexp.escape(operation)}/
        callers = (boundary.source_files + boundary.source_files("config"))
                  .flat_map { |file| boundary.matches_in(file, invocation) }
                  .map { |line| line.split(":").first }.uniq.sort
        expect(callers).to eq(expected)
      end
    end

    it "Organization & Access code never names the implementation" do
      outside = (boundary.source_files + boundary.source_files("config"))
                .reject { |file| file == impl || file == root || file.start_with?("app/services/inventory/", "lib/tasks/inventory") }
                .flat_map { |file| boundary.matches_in(file, /\bLocationWarehouseAssociation\b/) }
      expect(outside).to be_empty, "Go through OrganizationAccess::LocationWarehouse:\n#{outside.join("\n")}"
    end
  end

  describe "branch warehouse provisioning (Inventory & Purchasing)" do
    provisioning_contract = "app/services/organization_access/branch_provisioning.rb"
    provisioning_root     = "config/initializers/organization_access_branch_provisioning.rb"
    provisioning_impl     = "app/services/inventory/branch_warehouse_provisioning.rb"
    inventory_reference   = /\bInventory::|\bWarehouse\w*\b|\bwarehouses?\b|\bprovision_branch_warehouse\b/

    it "Organization & Access code names nothing from Inventory & Purchasing for it" do
      files = Dir.glob(Rails.root.join("app/services/organization_access/**/*.rb")).map { |f| f.delete_prefix("#{Rails.root}/") } +
              %w[app/controllers/admin/branches_controller.rb app/policies/branch_policy.rb]
      # The Organization & Access warehouse contracts are checked by their own
      # rules ("warehouse access provider" below; role_warehouse_scopes_spec.rb).
      offending = files.reject { |file| %w[app/services/organization_access/warehouse_access_provider.rb
                                           app/services/organization_access/role_warehouse_scopes.rb].include?(file) }
                       .flat_map { |file| boundary.matches_in(file, inventory_reference) }
      expect(offending).to be_empty, "Go through OrganizationAccess::BranchProvisioning:\n#{offending.join("\n")}"
    end

    it "only the composition root and Inventory & Purchasing name the implementation; it is the registered handler" do
      outside = (boundary.source_files + boundary.source_files("config"))
                .reject { |file| file == provisioning_impl || file == provisioning_root }
                .flat_map { |file| boundary.matches_in(file, /\bBranchWarehouseProvisioning\b/) }
      expect(outside).to be_empty, "Unexpected reference to the implementation:\n#{outside.join("\n")}"
      expect(boundary.matches_in(provisioning_root,
                                 /OrganizationAccess::BranchProvisioning\.register\(Inventory::BranchWarehouseProvisioning\)/)).to be_present
      expect(OrganizationAccess::BranchProvisioning.handler).to equal(Inventory::BranchWarehouseProvisioning)
      expect(boundary.matches_in(provisioning_contract, inventory_reference)).to be_empty
    end

    it "the narrow branch-warehouse entry points are reached only through the contract implementation" do
      %w[rename_branch_warehouse].each do |entry|
        callers = boundary.source_files.reject { |file| file == "app/services/inventory/warehouse_manager.rb" }
                          .flat_map { |file| boundary.matches_in(file, /\b#{entry}\b/) }
        expect(callers.map { |line| line.split(":").first }.uniq).to eq([ provisioning_impl ]), entry
      end
    end

    # Each operation has its fixed callers, all of which lock business -> branch first.
    # Locations redesign (2026-12-03): provision! and release! are retired —
    # no code may create or delete a warehouse for a location again.
    it "the retired provision! / release! / provision_branch_warehouse / release_branch_warehouse are named nowhere" do
      retired = /\bBranchProvisioning\.(?:provision|release)!|\b(?:provision_branch_warehouse|release_branch_warehouse|BranchWarehouseBackfill)\b/
      offending = (boundary.source_files + boundary.source_files("config")).flat_map { |file| boundary.matches_in(file, retired) }
      expect(offending).to be_empty, "Retired location warehouse provisioning:\n#{offending.join("\n")}"
      # Self-test: the pattern sees planted invocations.
      expect("BranchProvisioning.provision!(branch: b, actor: a)").to match(retired)
      expect("OrganizationAccess::BranchProvisioning.release!(branch: b)").to match(retired)
      expect("manager.provision_branch_warehouse(branch: b)").to match(retired)
    end

    {
      "rename!" => %w[app/services/organization_access/update_branch.rb]
    }.each do |operation, expected|
      it "only #{expected.map { |f| File.basename(f, '.rb') }.join(', ')} invoke the contract's #{operation}" do
        invocation = /\bBranchProvisioning\.#{Regexp.escape(operation)}/
        callers = (boundary.source_files + boundary.source_files("config"))
                  .flat_map { |file| boundary.matches_in(file, invocation) }
                  .map { |line| line.split(":").first }.uniq.sort
        expect(callers).to eq(expected)

        # Self-test: the pattern sees a planted invocation (qualified or not).
        expect("OrganizationAccess::BranchProvisioning.#{operation}(branch: b, actor: a)").to match(invocation)
        expect("BranchProvisioning.#{operation}(branch: b, actor: a)").to match(invocation)
      end
    end

    it "adds no Branch -> Warehouse association" do
      expect(Branch.reflect_on_all_associations.map(&:class_name)).not_to include("Warehouse")
    end
  end

  # Warehouse Architecture PR 5 (D1): which warehouses a user may reach is
  # resolved through the Organization & Access contract
  # OrganizationAccess::WarehouseAccessProvider, implemented by Inventory &
  # Purchasing (Inventory::WarehouseAccess) and wired in
  # config/initializers/organization_access_warehouse_access_provider.rb.
  # The contract is in the live path only per business: User#inventory_warehouse_ids
  # consults it once that business is switched to fail-closed (gradual
  # activation); any other caller must change these pins deliberately.
  # Inventory warehouse access (2026-11-27): the explicit warehouse scope of
  # each role permission, resolved through the Organization & Access contract
  # OrganizationAccess::WarehouseAccessProvider, implemented by Inventory &
  # Purchasing (Inventory::WarehouseAccess) and wired in
  # config/initializers/organization_access_warehouse_access_provider.rb.
  describe "warehouse access provider (Inventory & Purchasing)" do
    provider_contract = "app/services/organization_access/warehouse_access_provider.rb"
    provider_root     = "config/initializers/organization_access_warehouse_access_provider.rb"
    provider_impl     = "app/services/inventory/warehouse_access.rb"

    it "the contract names nothing from Inventory & Purchasing" do
      expect(boundary.matches_in(provider_contract,
                                 /\bInventory::|\bWarehouse(?!AccessProvider\b)\w*\b|\bwarehouse_assignments\b/)).to be_empty
    end

    it "only the composition root and Inventory & Purchasing name the implementation; it is the registered provider" do
      outside = (boundary.source_files + boundary.source_files("config"))
                .reject { |file| file.start_with?("app/services/inventory/", "app/controllers/inventory/", "app/policies/") || file == provider_root }
                .flat_map { |file| boundary.matches_in(file, /\bInventory::WarehouseAccess\b/) }
      expect(outside).to be_empty, "Unexpected reference to the implementation:\n#{outside.join("\n")}"
      expect(boundary.matches_in(provider_root,
                                 /OrganizationAccess::WarehouseAccessProvider\.register\(Inventory::WarehouseAccess\)/)).to be_present
      expect(OrganizationAccess::WarehouseAccessProvider.provider).to equal(Inventory::WarehouseAccess)
      expect(boundary.matches_in(provider_impl, /\bWarehouseAssignment\b|warehouse_access_fail_closed|access_all_warehouses/)).to be_empty
    end

    it "is consulted only by User#inventory_warehouse_ids" do
      callers = (boundary.source_files + boundary.source_files("config"))
                .reject { |file| [ provider_contract, provider_impl ].include?(file) }
                .flat_map { |file| boundary.matches_in(file, /\bscoped_warehouse_ids_for\b/) }
      expect(callers.map { |line| line.split(":").first }.uniq).to eq([ "app/models/user.rb" ])
    end
  end

  describe "inverse associations into other domains (classified, frozen)" do
    boundary::INVERSE_ASSOCIATIONS.each do |model, by_domain|
      it "#{model} holds exactly the classified associations, each to a model of the stated domain" do
        actual = boundary.outbound_associations(model)
        unknown = actual.map(&:class_name).uniq.reject { |name| boundary::DOMAIN_OF.key?(name) }
        expect(unknown).to be_empty, "Classify the owning domain of: #{unknown.join(', ')}"

        grouped = actual.reject { |a| boundary::DOMAIN_OF[a.class_name] == :organization_access }
                        .group_by { |a| boundary::DOMAIN_OF[a.class_name] }
                        .transform_values { |list| list.map(&:name).sort }
        expect(grouped).to eq(by_domain.transform_values(&:sort))
      end
    end
  end

  describe "WorkspaceHelper (UI shell navigation registry)" do
    it "names other domains' models only as policy(Model) gates (plus the classified workspace gates) and writes nothing" do
      offending = boundary.workspace_offending_lines(boundary.code_lines(boundary::WORKSPACE_HELPER))
                          .map { |number, line| "#{boundary::WORKSPACE_HELPER}:#{number}: #{line}" }
      expect(offending).to be_empty, "WorkspaceHelper may only gate on policy(Model):\n#{offending.join("\n")}"

      code = boundary.code_lines(boundary::WORKSPACE_HELPER).map(&:first).join
      expect(code).to include("policy(")
      boundary::WORKSPACE_GATES.each { |gate| expect(code).to include(gate), "#{gate} is no longer read — remove it" }
    end
  end

  describe "self-tests" do
    it "matches every name of the retired employee warehouse access system" do
      [
        "WarehouseAssignment.create!(user: u, warehouse: w)", "user.warehouse_assignments.destroy_all",
        "user.assigned_warehouses << w", "user.assigned_warehouse_ids = ids", "Inventory::UserWarehouseAssignments.assign(**a)",
        "OrganizationAccess::UserWarehouseAccess.assign(user: u, warehouse_ids: i)", "f.collection_check_boxes :assigned_warehouse_ids, w"
      ].each { |code| expect(code).to match(boundary::WAREHOUSE_ACCESS), code }
      [ "user.inventory_warehouse_ids(:view_products)", "PermissionRoleWarehouseScope.where(permission: p)" ]
        .each { |code| expect(code).not_to match(boundary::WAREHOUSE_ACCESS), code }
    end

    it "flags a warehouse write planted in Organization & Access code" do
      path = "app/services/organization_access/change_user_role.rb"
      allow(File).to receive(:read).and_call_original
      allow(File).to receive(:read).with(Rails.root.join(path)).and_return("user.assigned_warehouse_ids = []\n")

      expect(boundary.matches_in(path, boundary::WAREHOUSE_ACCESS)).not_to be_empty
    end

    it "flags a query planted in WorkspaceHelper" do
      allow(File).to receive(:read).and_call_original
      allow(File).to receive(:read).with(Rails.root.join(boundary::WORKSPACE_HELPER))
        .and_return("visible = policy(StockIssue).index?\nlow = Product.where(active: true).count\n")

      expect(boundary.workspace_offending_lines(boundary.code_lines(boundary::WORKSPACE_HELPER)).map(&:first)).to eq([ 2 ])
    end
  end
end
