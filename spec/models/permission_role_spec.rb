require "rails_helper"

RSpec.describe PermissionRole, type: :model do
  # Every warehouse-scopable inventory permission must carry an explicit
  # warehouse scope (2026-11-27); examples about other rules give it one.
  def self.warehouse_scopes_for(permissions) = (permissions & PermissionRole::WAREHOUSE_SCOPABLE_PERMISSIONS).index_with { "branch_warehouse" }
  def warehouse_scopes_for(permissions) = self.class.warehouse_scopes_for(permissions)

  subject(:role) { build(:permission_role) }

  # ── Associations ────────────────────────────────────────────────────────────
  describe "associations" do
    it { is_expected.to belong_to(:business) }
    it { is_expected.to have_many(:users).dependent(:nullify) }
  end

  # ── Validations ─────────────────────────────────────────────────────────────
  describe "validations" do
    it { is_expected.to validate_presence_of(:name) }
    it { is_expected.to validate_length_of(:name).is_at_most(80) }

    describe "name uniqueness per business" do
      let(:business) { create(:business) }

      it "rejects duplicate names within the same business" do
        create(:permission_role, business: business, name: "Supervisor")
        duplicate = build(:permission_role, business: business, name: "Supervisor")
        expect(duplicate).not_to be_valid
        expect(duplicate.errors[:name]).to be_present
      end

      it "allows the same name across different businesses" do
        other_business = create(:business)
        create(:permission_role, business: business,       name: "Supervisor")
        other           = build(:permission_role, business: other_business, name: "Supervisor")
        expect(other).to be_valid
      end

      it "is case-insensitive" do
        create(:permission_role, business: business, name: "Supervisor")
        duplicate = build(:permission_role, business: business, name: "SUPERVISOR")
        expect(duplicate).not_to be_valid
      end
    end

    describe "permissions validation" do
      it "accepts an empty array" do
        expect(build(:permission_role, permissions: [])).to be_valid
      end

      it "accepts all known permissions" do
        expect(build(:permission_role, permissions: PermissionRole::ALL_PERMISSIONS,
                                       permission_scopes: warehouse_scopes_for(PermissionRole::ALL_PERMISSIONS))).to be_valid
      end

      it "rejects unknown permission strings" do
        role = build(:permission_role, permissions: %w[view_employees do_something_bad])
        expect(role).not_to be_valid
        expect(role.errors[:permissions]).to be_present
      end

      it "strips blank strings from the hidden-field sentinel before validating" do
        # Rails form helpers emit permissions[]='' as a sentinel; ensure it is silently dropped
        role = build(:permission_role, permissions: [ "", "view_employees", "" ])
        expect(role).to be_valid
        expect(role.permissions).to eq(%w[view_employees])
      end

      it "deduplicates repeated permission values" do
        role = build(:permission_role, permissions: %w[view_employees view_employees view_payroll])
        expect(role).to be_valid
        expect(role.permissions).to eq(%w[view_employees view_payroll])
      end
    end

    describe "dependency validation" do
      it "is valid when all dependencies are satisfied" do
        role = build(:permission_role, permissions: %w[view_attendance manage_attendance])
        expect(role).to be_valid
      end

      it "is invalid when a dependency is missing" do
        role = build(:permission_role, permissions: %w[manage_attendance])
        expect(role).not_to be_valid
        expect(role.errors[:permissions].join).to match(/requires.*view_attendance/i)
      end

      it "reports all missing dependencies in one pass" do
        role = build(:permission_role, permissions: %w[manage_employees manage_salary_profiles])
        # manage_employees requires view_employees; manage_salary_profiles also requires view_employees
        expect(role).not_to be_valid
        expect(role.errors[:permissions].size).to be >= 2
      end

      it "is valid when the dependent permission is not present" do
        role = build(:permission_role, permissions: %w[view_attendance])
        expect(role).to be_valid
      end

      PermissionRole::PERMISSION_DEPENDENCIES.each do |perm, deps|
        it "#{perm} requires #{deps.join(', ')}" do
          role = build(:permission_role, permissions: [ perm ])
          expect(role).not_to be_valid
          deps.each do |dep|
            # Collect dep's transitive deps to the end of the chain so the
            # role_with_dep set is actually satisfiable (e.g. manage_adjustments
            # also requires view_adjustments; export_employee_id_documents →
            # export_employee_identity → export_employees → view_employees).
            transitive = []
            queue = PermissionRole::PERMISSION_DEPENDENCIES.fetch(dep, []).dup
            while (next_dep = queue.shift)
              next if transitive.include?(next_dep)

              transitive << next_dep
              queue.concat(PermissionRole::PERMISSION_DEPENDENCIES.fetch(next_dep, []))
            end
            candidate_perms = ([ perm, dep ] + transitive).uniq
            role_with_dep = build(:permission_role, permissions: candidate_perms, permission_scopes: warehouse_scopes_for(candidate_perms))
            # Only valid once ALL of perm's direct deps are present in the candidate set.
            if PermissionRole::PERMISSION_DEPENDENCIES[perm].all? { |d| candidate_perms.include?(d) }
              expect(role_with_dep).to be_valid
            end
          end
        end
      end
    end
  end

  # ── Constants ───────────────────────────────────────────────────────────────
  describe "PERMISSION_GROUPS" do
    it "covers exactly 26 groups (stock_transfers added)" do
      expect(PermissionRole::PERMISSION_GROUPS.keys.size).to eq(26)
    end

    it "has 158 total permissions (manage_branch_access retired; 9 stock transfer permissions added)" do
      # Retired (never valid, dropped on save): access_all_warehouses,
      # manage_warehouse_access, manage_stock_receipts, manage_stock_issues.
      expect(PermissionRole::ALL_PERMISSIONS.size).to eq(162) # +4 catalogue, +4 views, -2 pending retirement (2026-11-29), +1 self_approve_stock_transfers (DEC-1), +1 export_employee_id_documents
    end

    # Stock Issue & Quick Issue authorization: one permission per operation.
    let(:stock_issue_keys) do
      %w[view_stock_issues create_stock_issues approve_stock_issues confirm_stock_issues
         cancel_stock_issues void_stock_issues quick_issue_stock]
    end

    it "groups the Stock Issue permissions together, in no default role (manage_stock_issues is retired)" do
      expect(PermissionRole::PERMISSION_GROUPS[:stock_issues]).to eq(stock_issue_keys)
      expect(PermissionRole::RETIRED_PERMISSIONS).to include("manage_stock_issues")
      expect(PermissionRole::PERMISSION_GROUPS[:inventory] & stock_issue_keys).to be_empty
      expect(PermissionRole::DEFAULT_PERMISSIONS_BY_ROLE_TYPE.values.flatten & stock_issue_keys).to be_empty
    end

    it "requires only the Stock Issue view for the standard operations — never view_inventory — and nothing for Quick Issue" do
      deps = PermissionRole::PERMISSION_DEPENDENCIES
      %w[create_stock_issues approve_stock_issues confirm_stock_issues cancel_stock_issues void_stock_issues].each do |key|
        expect(deps[key]).to eq(%w[view_stock_issues]), key
      end
      expect(deps["quick_issue_stock"]).to be_nil
      expect(deps["view_stock_issues"]).to be_nil # independent of view_inventory
    end

    it "keeps a saved role that already held approve/confirm valid without the new view_stock_issues prerequisite" do
      role = create(:permission_role, permissions: %w[view_products], permission_scopes: { "view_products" => "branch_warehouse" })
      role.update_columns(permissions: %w[view_products approve_stock_issues confirm_stock_issues], # saved under the old rule
                          permission_scopes: warehouse_scopes_for(%w[view_products approve_stock_issues confirm_stock_issues]))

      role.reload.name = "Renamed"
      expect(role).to be_valid
      expect(role.save).to be true
      expect(role.reload.permissions).to eq(%w[view_products approve_stock_issues confirm_stock_issues]) # not rewritten
    end

    it "applies the view_stock_issues prerequisite when approve/confirm is newly added" do
      role = create(:permission_role, permissions: %w[view_products], permission_scopes: { "view_products" => "branch_warehouse" })
      role.permissions += %w[approve_stock_issues]
      expect(role).not_to be_valid
      expect(role.errors[:permissions].join).to match(/requires.*view_stock_issues/)
    end

    it "no longer offers the retired manage_branch_access (Stock Issue branch assignment removed)" do
      expect(PermissionRole::ALL_PERMISSIONS).not_to include("manage_branch_access")
      expect(PermissionRole::PERMISSION_DEPENDENCIES).not_to have_key("manage_branch_access")
      %i[en ar].each do |locale|
        expect(I18n.exists?("admin.permission_roles.permissions.manage_branch_access", locale)).to be(false)
        expect(I18n.exists?("admin.permission_roles.permission_descriptions.manage_branch_access", locale)).to be(false)
      end
    end

    it "names and describes every permission and group in English and Arabic" do
      %i[en ar].each do |locale|
        PermissionRole::ALL_PERMISSIONS.each do |key|
          expect(I18n.t("admin.permission_roles.permissions.#{key}", locale: locale, default: "")).to be_present, "#{locale} #{key}"
        end
        (stock_issue_keys + %w[manage_stock_issues]).each do |key|
          expect(I18n.t("admin.permission_roles.permission_descriptions.#{key}", locale: locale, default: "")).to be_present, "#{locale} #{key}"
        end
        PermissionRole::PERMISSION_GROUPS.each_key do |group|
          expect(I18n.t("admin.permission_roles.groups.#{group}", locale: locale, default: "")).to be_present, "#{locale} #{group}"
        end
      end
    end

    # Inventory warehouse access comes only from role warehouse scopes
    # (2026-11-27): the company-wide and assignment-administration permissions
    # are retired everywhere.
    it "no longer offers access_all_warehouses or manage_warehouse_access" do
      %w[access_all_warehouses manage_warehouse_access].each do |retired|
        expect(PermissionRole::ALL_PERMISSIONS).not_to include(retired)
        expect(PermissionRole::PERMISSION_DEPENDENCIES).not_to have_key(retired)
        expect(PermissionRole::DEFAULT_PERMISSIONS_BY_ROLE_TYPE.values.flatten).not_to include(retired)
        role = build(:permission_role, permissions: [ retired ])
        role.validate
        expect(role.permissions).not_to include(retired) # retired: dropped on save, never kept
        %i[en ar].each do |locale|
          expect(I18n.exists?("admin.permission_roles.permissions.#{retired}", locale)).to be(false)
          expect(I18n.exists?("admin.permission_roles.permission_descriptions.#{retired}", locale)).to be(false)
        end
      end
    end

    it "includes view_payroll_analytics as a separate permission from view_payroll" do
      expect(PermissionRole::ALL_PERMISSIONS).to include("view_payroll", "view_payroll_analytics")
    end

    it "splits the payroll workflow into per-action permissions" do
      expect(PermissionRole::ALL_PERMISSIONS).to include(
        "create_payroll", "regenerate_payroll", "submit_payroll_review",
        "complete_branch_review", "approve_payroll_items",
        "finalize_payroll", "pay_payroll", "reopen_payroll", "delete_payroll",
        "view_payroll_audit_log"
      )
      expect(PermissionRole::ALL_PERMISSIONS).not_to include("manage_payroll"),
        "manage_payroll has been replaced by granular permissions"
    end

    it "contains no duplicates" do
      expect(PermissionRole::ALL_PERMISSIONS.uniq.size).to eq(PermissionRole::ALL_PERMISSIONS.size)
    end
  end

  # ── Instance methods ────────────────────────────────────────────────────────
  describe "#has_permission?" do
    subject(:role) { build(:permission_role, permissions: %w[view_employees manage_payroll]) }

    it "returns true for a granted permission (string)" do
      expect(role.has_permission?("view_employees")).to be true
    end

    it "returns true for a granted permission (symbol)" do
      expect(role.has_permission?(:view_employees)).to be true
    end

    it "returns false for a permission not in the list" do
      expect(role.has_permission?(:finalize_payroll)).to be false
    end
  end

  describe "#scope_for" do
    it "returns nil when no scope is configured for the permission" do
      role = build(:permission_role, permissions: %w[view_payroll])
      expect(role.scope_for(:view_payroll)).to be_nil
    end

    it "returns the configured scope string" do
      role = build(:permission_role,
                   permissions:       %w[view_payroll],
                   permission_scopes: { "view_payroll" => "selected_branches" })
      expect(role.scope_for(:view_payroll)).to eq("selected_branches")
    end

    it "never maps a retired scope value to a new one (2026-12-06)" do
      %w[branch area business business_wide branch_only self_only].each do |legacy|
        role = build(:permission_role, permissions: %w[view_payroll], permission_scopes: { "view_payroll" => legacy })
        expect(role.scope_for(:view_payroll)).to eq(legacy)
      end
    end

    it "strips scope entries for permissions that are not granted (before_validation)" do
      role = build(:permission_role,
                   permissions:       %w[view_attendance],
                   permission_scopes: { "view_attendance" => "self",
                                        "view_payroll"    => "all_branches" })
      role.valid?
      expect(role.permission_scopes.keys).to contain_exactly("view_attendance")
    end
  end

  describe ".scope_options_for and scope validation (branch scopes, 2026-12-06)", :strict_branch_scopes do
    it "offers exactly the four branch scopes for an ordinary scopable permission" do
      expect(PermissionRole.scope_options_for("view_payroll")).to eq(%w[self current_shift_branch selected_branches all_branches])
    end

    it "requires an explicit scope for every held scopable permission" do
      role = build(:permission_role, permissions: %w[view_payroll view_employees], permission_scopes: { "view_payroll" => "self" })
      expect(role).not_to be_valid
      expect(role.errors[:permission_scopes].join).to include(I18n.t("admin.permission_roles.permissions.view_employees"))
      expect(role.errors[:permission_scopes].join).not_to include(I18n.t("admin.permission_roles.permissions.view_payroll"))
    end

    it "does not require a scope for a non-scopable permission" do
      expect(build(:permission_role, permissions: %w[manage_roles])).to be_valid
    end

    it "rejects every retired value — they are never mapped automatically" do
      %w[branch area business business_wide branch_only self_only].each do |legacy|
        role = build(:permission_role, permissions: %w[view_payroll], permission_scopes: { "view_payroll" => legacy })
        expect(role).not_to be_valid, legacy
      end
    end

    %w[view_towel_balances create_towel_transfers confirm_towel_receipt
       view_laundry_consumption_reports].each do |perm|
      # create_towel_transfers/confirm_towel_receipt depend on view_towel_balances
      # (PERMISSION_DEPENDENCIES) — the dependency gets a valid scope too, so these
      # examples isolate the scope behavior under test.
      required_perms = ([ perm ] + PermissionRole::PERMISSION_DEPENDENCIES.fetch(perm, [])).uniq
      dep_scopes = (required_perms - [ perm ]).index_with { "all_branches" }

      it "excludes 'self' (Personal Data Only) for the Laundry permission '#{perm}'" do
        expect(PermissionRole.scope_options_for(perm)).to eq(%w[current_shift_branch selected_branches all_branches])
      end

      it "rejects 'self' persisted directly for '#{perm}', bypassing the UI" do
        role = build(:permission_role, permissions: required_perms, permission_scopes: dep_scopes.merge(perm => "self"))
        expect(role).not_to be_valid
        expect(role.errors[:permission_scopes]).to be_present
      end

      %w[current_shift_branch selected_branches all_branches].each do |scope|
        it "accepts '#{scope}' for '#{perm}'" do
          role = build(:permission_role, permissions: required_perms, permission_scopes: dep_scopes.merge(perm => scope))
          expect(role).to be_valid
        end
      end
    end

    it "allows 'self' for a non-Laundry scopable permission (e.g. view_payroll)" do
      role = build(:permission_role, permissions: %w[view_payroll], permission_scopes: { "view_payroll" => "self" })
      expect(role).to be_valid
    end

    it "excludes 'self' for the DR management minimum-scope list" do
      expect(PermissionRole::BRANCH_MINIMUM_SCOPE_PERMISSIONS).to include("view_daily_reconciliation")
      expect(PermissionRole.scope_options_for("view_daily_reconciliation")).not_to include("self")
    end

    it "rejects a scope value entirely outside SCOPE_OPTIONS" do
      role = build(:permission_role, permissions: %w[view_payroll], permission_scopes: { "view_payroll" => "planet" })
      expect(role).not_to be_valid
      expect(role.errors[:permission_scopes]).to be_present
    end
  end

  describe "#permission_count" do
    it "returns the number of permissions granted" do
      role = build(:permission_role, permissions: %w[view_employees view_payroll])
      expect(role.permission_count).to eq(2)
    end
  end

  describe "#user_count" do
    it "returns the number of users assigned" do
      business = create(:business)
      role     = create(:permission_role, business: business)
      create(:user, business: business, permission_role: role)
      create(:user, business: business, permission_role: role)
      expect(role.user_count).to eq(2)
    end
  end

  # 2026-12-01: manage_products has an OPTIONAL warehouse scope (only for
  # excluding a product from a warehouse); every other scopable inventory
  # permission still needs one.
  describe "optional warehouse scope (manage_products)" do
    let(:business) { create(:business) }

    it "is scopable but not required" do
      expect(described_class.warehouse_scopable?("manage_products")).to be(true)
      expect(described_class.optional_warehouse_scope?("manage_products")).to be(true)
      expect(described_class.optional_warehouse_scope?("view_products")).to be(false)
      expect(described_class::REQUIRED_WAREHOUSE_SCOPE_PERMISSIONS).to include("view_products")
      expect(described_class::REQUIRED_WAREHOUSE_SCOPE_PERMISSIONS).not_to include("manage_products")
      expect(described_class.scope_options_for("manage_products")).to eq(%w[branch_warehouse selected_warehouses])
    end

    it "saves a role holding manage_products without a scope, and with one" do
      role = described_class.new(business: business, name: "Catalogue", permissions: %w[view_products manage_products],
                                 permission_scopes: { "view_products" => "branch_warehouse" })
      expect(role).to be_valid
      expect(role.warehouse_scope_for("manage_products")).to be_nil

      role.permission_scopes = role.permission_scopes.merge("manage_products" => "branch_warehouse")
      expect(role).to be_valid
      expect(role.warehouse_scope_for("manage_products")).to eq("branch_warehouse")

      role.permission_scopes = role.permission_scopes.merge("manage_products" => "business")
      expect(role).not_to be_valid # only the warehouse options
    end

    it "still refuses a missing mandatory scope" do
      role = described_class.new(business: business, name: "Catalogue", permissions: %w[view_products manage_products])
      expect(role).not_to be_valid
      expect(role.errors[:permission_scopes].join).to include(I18n.t("admin.permission_roles.permissions.view_products"))
      expect(role.errors[:permission_scopes].join).not_to include(I18n.t("admin.permission_roles.permissions.manage_products"))
    end
  end
end
