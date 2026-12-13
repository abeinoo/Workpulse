require "rails_helper"

RSpec.describe PayrollLineItemPolicy, type: :model do
  let(:business)    { create(:business) }
  let(:branch)      { create(:branch, business: business) }
  let(:super_admin) { create(:user, :super_admin, business: business) }
  let(:accountant)  { create(:user, :accountant,  business: business) }
  let(:manager)     { create(:user, :branch_manager, business: business) }
  let(:employee)    { create(:user, business: business) }

  let(:shift) { create(:shift, :fixed_time, business: business) }

  before do
    manage_branch!(manager, branch)
    # Branch membership is shift-driven: assign the employee to the branch.
    create(:shift_assignment, user: employee, branch: branch, shift: shift)
  end

  let(:period)    { create(:payroll_period, business: business, branch: branch) }
  let(:entry)     { create(:payroll_entry,  payroll_period: period, user: employee) }
  let(:line_item) { create(:payroll_line_item, :late_penalty, payroll_entry: entry) }

  subject { described_class }

  describe "approve?" do
    it "permits super_admin" do
      expect(subject.new(super_admin, line_item).approve?).to be true
    end

    it "permits accountant with approve_adjustments" do
      expect(subject.new(accountant, line_item).approve?).to be true
    end

    it "permits branch_manager with approve_adjustments" do
      expect(subject.new(manager, line_item).approve?).to be true
    end

    it "denies employee" do
      expect(subject.new(employee, line_item).approve?).to be false
    end
  end

  describe "reject?" do
    it "permits super_admin" do
      expect(subject.new(super_admin, line_item).reject?).to be true
    end

    it "permits accountant with approve_adjustments" do
      expect(subject.new(accountant, line_item).reject?).to be true
    end

    it "permits branch_manager with approve_adjustments" do
      expect(subject.new(manager, line_item).reject?).to be true
    end

    it "denies employee" do
      expect(subject.new(employee, line_item).reject?).to be false
    end

    context "branch_manager from a different branch also has approve_adjustments" do
      let(:other_branch)  { create(:branch, business: business) }
      let(:other_manager) { create(:user, :branch_manager, business: business) }


      it "permits manager from another branch with approve_adjustments" do
        expect(subject.new(other_manager, line_item).reject?).to be true
      end
    end
  end

  describe "waive_deduction? / restore_deduction?" do
    let(:manual_deduction) { create(:payroll_line_item, :manual_deduction, payroll_entry: entry) }

    it "permits super_admin" do
      expect(subject.new(super_admin, manual_deduction).waive_deduction?).to be true
    end

    it "permits accountant (has manage_payroll_deduction_waivers)" do
      expect(subject.new(accountant, manual_deduction).waive_deduction?).to be true
      expect(subject.new(accountant, manual_deduction).restore_deduction?).to be true
    end

    it "denies branch_manager (approve_adjustments but no waiver permission)" do
      expect(subject.new(manager, manual_deduction).waive_deduction?).to be false
    end

    it "denies employee" do
      expect(subject.new(employee, manual_deduction).waive_deduction?).to be false
    end

    it "denies waiving a deduction type not on the waivable allowlist, even for accountant" do
      advance = create(:payroll_line_item, :advance_deduction, payroll_entry: entry)
      expect(subject.new(accountant, advance).waive_deduction?).to be false
    end

    it "permits waiving other allowlisted deduction types (e.g. late_penalty), not just manual_deduction" do
      expect(subject.new(accountant, line_item).waive_deduction?).to be true
    end

    it "blocks waiving on a finalized period" do
      finalized = create(:payroll_period, business: business)
      f_entry   = create(:payroll_entry, payroll_period: finalized, user: create(:user, business: business))
      f_item    = create(:payroll_line_item, :manual_deduction, payroll_entry: f_entry)
      lock_payroll_period!(finalized, :finalized)
      expect(subject.new(accountant, f_item).waive_deduction?).to be false
    end

    it "denies an accountant from a different business" do
      other_accountant = create(:user, :accountant)
      expect(subject.new(other_accountant, manual_deduction).waive_deduction?).to be false
    end
  end

  describe "cancel_addition?" do
    let(:bonus) { create(:payroll_line_item, :commission, payroll_entry: entry) }

    it "permits super_admin" do
      expect(subject.new(super_admin, bonus).cancel_addition?).to be true
    end

    it "permits accountant (has manage_payroll_addition_cancellations)" do
      expect(subject.new(accountant, bonus).cancel_addition?).to be true
    end

    it "denies branch_manager (approve_adjustments but no cancellation permission)" do
      expect(subject.new(manager, bonus).cancel_addition?).to be false
    end

    it "denies employee" do
      expect(subject.new(employee, bonus).cancel_addition?).to be false
    end

    it "permits cancelling overtime (system-generated addition, not just manager-submitted bonuses)" do
      overtime_item = create(:payroll_line_item, :overtime, payroll_entry: entry)
      expect(subject.new(accountant, overtime_item).cancel_addition?).to be true
    end

    it "denies cancelling a deduction, even for accountant" do
      expect(subject.new(accountant, line_item).cancel_addition?).to be false
    end

    it "denies cancelling an addition that is already cancelled" do
      bonus.update!(addition_cancelled: true)
      expect(subject.new(accountant, bonus).cancel_addition?).to be false
    end

    it "blocks cancelling on a finalized period" do
      finalized = create(:payroll_period, business: business)
      f_entry   = create(:payroll_entry, payroll_period: finalized, user: create(:user, business: business))
      f_bonus   = create(:payroll_line_item, :commission, payroll_entry: f_entry)
      lock_payroll_period!(finalized, :finalized)
      expect(subject.new(accountant, f_bonus).cancel_addition?).to be false
    end

    it "denies an accountant from a different business" do
      other_accountant = create(:user, :accountant)
      expect(subject.new(other_accountant, bonus).cancel_addition?).to be false
    end
  end

  describe "Scope" do
    let!(:line_item)       { create(:payroll_line_item, :late_penalty, payroll_entry: entry) }
    let!(:other_line_item) { create(:payroll_line_item, :late_penalty) }

    it "super_admin sees all items in business" do
      scope = described_class::Scope.new(super_admin, PayrollLineItem).resolve
      expect(scope).to include(line_item)
      expect(scope).not_to include(other_line_item)
    end

    it "accountant sees all items in business" do
      scope = described_class::Scope.new(accountant, PayrollLineItem).resolve
      expect(scope).to include(line_item)
      expect(scope).not_to include(other_line_item)
    end

    it "employee sees only their own line items" do
      scope = described_class::Scope.new(employee, PayrollLineItem).resolve
      expect(scope).to include(line_item)
      expect(scope).not_to include(other_line_item)
    end

    describe "branch_manager scope — EmployeeScope delegation" do
      it "includes line items for employees assigned to their branch (active ShiftAssignment)" do
        scope = described_class::Scope.new(manager, PayrollLineItem).resolve
        expect(scope).to include(line_item)
      end

      it "excludes line items for employees in a different branch" do
        other_branch = create(:branch, business: business)
        other_emp    = create(:user, business: business)
        create(:shift_assignment, user: other_emp, branch: other_branch, shift: shift)
        other_entry = create(:payroll_entry, payroll_period: period, user: other_emp)
        other_item  = create(:payroll_line_item, :late_penalty, payroll_entry: other_entry)

        scope = described_class::Scope.new(manager, PayrollLineItem).resolve
        expect(scope).not_to include(other_item)
      end

      it "excludes line items for employees with no active assignment (no manager_id ownership)" do
        floating       = create(:user, business: business)
        floating_entry = create(:payroll_entry, payroll_period: period, user: floating)
        floating_item  = create(:payroll_line_item, :late_penalty, payroll_entry: floating_entry)

        scope = described_class::Scope.new(manager, PayrollLineItem).resolve
        expect(scope).not_to include(floating_item)
      end

      it "excludes items from a completely different business" do
        scope = described_class::Scope.new(manager, PayrollLineItem).resolve
        expect(scope).not_to include(other_line_item)
      end
    end

    describe "view_payroll scope respects scope_for configuration" do
      it "business scope (accountant default) sees all business items" do
        scope = described_class::Scope.new(accountant, PayrollLineItem).resolve
        expect(scope).to include(line_item)
        expect(scope).not_to include(other_line_item)
      end

      it "branch scope limits to employees assigned to the manager's branches" do
        scoped_manager = create(:user, business: business)
        role = create(:permission_role, business: business,
                      permissions: %w[view_payroll],
                      permission_scopes: { "view_payroll" => "selected_branches" })
        scoped_manager.update_column(:permission_role_id, role.id)
        branch_a = create(:branch, business: business)
        manage_branch!(scoped_manager, branch_a)
        managed_emp   = create(:user, business: business)
        create(:shift_assignment, user: managed_emp, branch: branch_a, shift: shift)
        managed_entry = create(:payroll_entry, payroll_period: period, user: managed_emp)
        managed_item  = create(:payroll_line_item, :late_penalty, payroll_entry: managed_entry)

        scope = described_class::Scope.new(scoped_manager, PayrollLineItem).resolve
        expect(scope).to include(managed_item)
        # employee from branch (from outer `before`) is not in scoped_manager's branches
        expect(scope).not_to include(line_item)
      end
    end
  end

  # ── Payroll locking: finalized / paid periods ─────────────────────────────
  describe "locking" do
    let(:finalized_period) { create(:payroll_period, business: business) }
    let(:finalized_entry) do
      create(:payroll_entry, payroll_period: finalized_period, user: create(:user, business: business))
    end
    # Built while open, then locked: a locked period's line items cannot be written.
    let(:locked_item) do
      create(:payroll_line_item, :late_penalty, payroll_entry: finalized_entry)
        .tap { lock_payroll_period!(finalized_period, :finalized) }
    end

    it "blocks approve? on a finalized period" do
      expect(described_class.new(super_admin, locked_item).approve?).to be false
    end

    it "blocks reject? on a finalized period" do
      expect(described_class.new(super_admin, locked_item).reject?).to be false
    end

    it "blocks waive_deduction? on a finalized period" do
      expect(described_class.new(accountant, locked_item).waive_deduction?).to be false
    end

    it "permits approve? on a draft period" do
      draft_entry = create(:payroll_entry, payroll_period: period, user: create(:user, business: business))
      draft_item  = create(:payroll_line_item, :late_penalty, payroll_entry: draft_entry)
      expect(described_class.new(super_admin, draft_item).approve?).to be true
    end
  end
end
