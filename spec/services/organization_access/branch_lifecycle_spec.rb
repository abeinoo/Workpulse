require "rails_helper"

# BUG-026 — adopted branch lifecycle: deactivate instead of delete, keep at least
# one active branch, delete only a never-used branch, audit every completed
# transition and nothing else.
RSpec.describe "Branch lifecycle services (BUG-026)" do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:branch)  { create(:branch, business: business, name: "Retiring", active: true) }
  let!(:other_active_branch) { create(:branch, business: business, name: "Main", active: true) }
  let(:employee) { create(:user, business: business) }

  def deactivate(id = branch.id, actor: owner, reason: "Closed for renovation")
    OrganizationAccess::DeactivateBranch.new(id, actor: actor, reason: reason).call
  end

  def reactivate(id = branch.id, actor: owner, reason: nil)
    OrganizationAccess::ReactivateBranch.new(id, actor: actor, reason: reason).call
  end

  def delete_branch(id = branch.id, actor: owner, reason: "Created by mistake")
    OrganizationAccess::DeleteBranch.new(id, actor: actor, reason: reason).call
  end

  def branch_audits(action = nil)
    scope = AuditLog.where(auditable_type: "Branch", auditable_id: branch.id)
    action ? scope.where(action: action) : scope
  end

  def business_day = BusinessDay.current(context: business)

  # Attendance + raw punch + legacy branch-linked payroll + an expense + the
  # shift assignment the attendance factory creates at the branch — ended
  # before today's business day, so it is history.
  def with_history
    record = create(:attendance_record, :checked_out, business: business, user: employee, branch: branch)
    record.shift_assignment.update_column(:effective_to, business_day - 1)
    punch  = create(:biometric_punch_log, business: business, employee: employee, attendance_record: record)
    period = create(:payroll_period, :finalized, business: business, branch: branch)
    entry  = create(:payroll_entry, payroll_period: period, user: employee)
    item   = create(:payroll_line_item, payroll_entry: entry)
    expense = create(:expense, business: business, branch: branch)
    { record: record, punch: punch, period: period, entry: entry, item: item, expense: expense,
      assignment: record.shift_assignment }
  end

  describe OrganizationAccess::DeactivateBranch do
    it "deactivates the branch and keeps every historical record and branch reference" do
      history = with_history

      result = deactivate

      expect(result).to be_ok
      expect(branch.reload).not_to be_active
      expect(AttendanceRecord.find(history[:record].id).branch_id).to eq(branch.id)
      expect(BiometricPunchLog.exists?(history[:punch].id)).to be(true)
      expect(PayrollPeriod.find(history[:period].id).branch_id).to eq(branch.id)
      expect(PayrollEntry.exists?(history[:entry].id)).to be(true)
      expect(PayrollLineItem.exists?(history[:item].id)).to be(true)
      expect(Expense.find(history[:expense].id).branch_id).to eq(branch.id)
      expect(history[:assignment].reload.branch_id).to eq(branch.id)
    end

    it "writes one audit entry with the actor, business, change and reason" do
      expect(deactivate).to be_ok

      audit = branch_audits("deactivate").sole
      expect(audit.actor).to eq(owner)
      expect(audit.business_id).to eq(business.id)
      expect(audit.changes_json).to eq("active" => [ true, false ])
      expect(audit.metadata).to include("reason" => "Closed for renovation", "branch_name" => "Retiring")
    end

    it "requires a reason" do
      result = deactivate(reason: "  ")

      expect(result.error).to eq(:reason_required)
      expect(branch.reload).to be_active
      expect(branch_audits).to be_empty
    end

    it "refuses to deactivate the last active branch" do
      other_active_branch.update_column(:active, false)

      result = deactivate

      expect(result.error).to eq(:last_active_branch)
      expect(branch.reload).to be_active
      expect(branch_audits).to be_empty
    end

    describe "staff assignments still in effect (Decision 1)" do
      let(:shift) { create(:shift, :fixed_time, business: business) }

      def assign(from:, to: nil)
        create(:shift_assignment, user: create(:user, business: business), shift: shift, branch: branch,
                                  effective_from: from, effective_to: to)
      end

      shared_examples "refused while staff are assigned" do
        it "refuses, leaves the branch active and the assignment untouched, and writes no audit entry" do
          before_state = assignment.reload.attributes

          result = deactivate

          expect(result.error).to eq(:active_assignments)
          expect(branch.reload).to be_active
          expect(assignment.reload.attributes).to eq(before_state)
          expect(branch_audits).to be_empty
        end
      end

      context "with a current open-ended assignment" do
        let!(:assignment) { assign(from: business_day - 30) }

        it_behaves_like "refused while staff are assigned"
      end

      context "with an assignment ending today (still in effect)" do
        let!(:assignment) { assign(from: business_day - 30, to: business_day) }

        it_behaves_like "refused while staff are assigned"
      end

      context "with an upcoming assignment" do
        let!(:assignment) { assign(from: business_day + 7) }

        it_behaves_like "refused while staff are assigned"
      end

      context "with only ended assignments" do
        let!(:assignment) { assign(from: business_day - 60, to: business_day - 1) }

        it "deactivates and keeps the ended assignment and its branch" do
          expect(deactivate).to be_ok
          expect(branch.reload).not_to be_active
          expect(assignment.reload).to have_attributes(branch_id: branch.id, effective_to: business_day - 1)
          expect(branch_audits("deactivate").count).to eq(1)
        end
      end

      it "is not blocked by another branch's current assignments" do
        create(:shift_assignment, user: create(:user, business: business), shift: shift, branch: other_active_branch,
                                  effective_from: business_day - 30)

        expect(deactivate).to be_ok
      end
    end

    it "refuses an already inactive branch without a second audit entry" do
      branch.update_column(:active, false)

      expect(deactivate.error).to eq(:already_inactive)
      expect(branch_audits).to be_empty
    end

    it "rolls back when the audit entry cannot be written" do
      allow(AuditLog).to receive(:create!).and_raise(ActiveRecord::StatementInvalid, "audit insert failed")

      result = deactivate

      expect(result).not_to be_ok
      expect(result.error).to eq(:failed)
      expect(branch.reload).to be_active
    end

    it "refuses a user without manage_branches" do
      clerk = create(:user, business: business)

      expect(deactivate(actor: clerk).error).to eq(:not_authorized)
      expect(branch.reload).to be_active
      expect(branch_audits).to be_empty
    end

    it "cannot reach another business's branch" do
      foreign = create(:branch, business: create(:business))

      expect { deactivate(foreign.id) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(foreign.reload).to be_active
    end
  end

  describe OrganizationAccess::ReactivateBranch do
    before { branch.update_column(:active, false) }

    it "reactivates the branch and audits it" do
      result = reactivate(reason: "Reopened")

      expect(result).to be_ok
      expect(branch.reload).to be_active
      audit = branch_audits("reactivate").sole
      expect(audit.changes_json).to eq("active" => [ false, true ])
      expect(audit.metadata).to include("reason" => "Reopened")
    end

    # Inactive branches are not backfilled — they get their branch warehouse
    # when they are reactivated (2026-12-02).
    it "provisions the branch warehouse of a branch that has none, in the same change" do
      expect(reactivate).to be_ok
      expect(Warehouse.where(branch_id: branch.id).sole).to have_attributes(kind: "branch", name: "Retiring – المخزن")
      expect(AuditLog.where(auditable_type: "Warehouse", action: "create").sole.metadata).to include("source" => "branch_provisioning")
    end

    it "keeps an existing branch warehouse as it is" do
      reactivate
      branch.update_column(:active, false)
      existing = Warehouse.find_by!(branch_id: branch.id)

      expect { expect(reactivate).to be_ok }.not_to change(AuditLog.where(auditable_type: "Warehouse"), :count)
      expect(Warehouse.where(branch_id: branch.id).pluck(:id)).to eq([ existing.id ])
    end

    it "is not reactivated when its warehouse cannot be provisioned (name taken) — nothing changes" do
      business.warehouses.create!(name: "Retiring – المخزن", kind: "central")

      result = reactivate
      expect(result.error).to eq(:warehouse_provisioning_failed)
      expect(result.message).to eq(I18n.t("inventory.warehouses.errors.name_taken", name: "Retiring – المخزن"))
      expect(branch.reload).not_to be_active
      expect(branch_audits).to be_empty
    end

    it "refuses an already active branch without an audit entry" do
      branch.update_column(:active, true)

      expect(reactivate.error).to eq(:already_active)
      expect(branch_audits).to be_empty
    end
  end

  describe OrganizationAccess::DeleteBranch do
    it "deletes a never-used branch and audits a snapshot of it" do
      result = delete_branch

      expect(result).to be_ok
      expect(Branch.exists?(branch.id)).to be(false)
      audit = branch_audits("destroy").sole
      expect(audit.actor).to eq(owner)
      expect(audit.metadata).to include("name" => "Retiring", "branch_type" => "sales", "reason" => "Created by mistake")
    end

    it "refuses a branch with history and keeps everything" do
      history = with_history

      result = delete_branch

      expect(result.error).to eq(:has_history)
      expect(Branch.exists?(branch.id)).to be(true)
      expect(AttendanceRecord.exists?(history[:record].id)).to be(true)
      expect(BiometricPunchLog.exists?(history[:punch].id)).to be(true)
      expect(PayrollPeriod.exists?(history[:period].id)).to be(true)
      expect(PayrollLineItem.exists?(history[:item].id)).to be(true)
      expect(history[:assignment].reload.branch_id).to eq(branch.id)
      expect(branch_audits).to be_empty
    end

    it "refuses a branch with attendance history only" do
      record = create(:attendance_record, :checked_out, business: business, user: employee, branch: branch)

      expect(delete_branch.error).to eq(:has_history)
      expect(AttendanceRecord.exists?(record.id)).to be(true)
      expect(record.shift_assignment.reload.branch_id).to eq(branch.id)
    end

    it "refuses a branch referenced only by a database foreign key, rolling everything back" do
      DailyReconciliation.create_for!(branch: branch)

      expect(delete_branch.error).to eq(:has_history)
      expect(Branch.exists?(branch.id)).to be(true)
      expect(branch_audits).to be_empty
    end

    it "refuses a branch that has lifecycle history (once deactivated)" do
      expect(deactivate).to be_ok

      expect(delete_branch.error).to eq(:has_history)
      expect(Branch.exists?(branch.id)).to be(true)
      expect(branch_audits.pluck(:action)).to eq([ "deactivate" ])
    end

    it "refuses to delete the last active branch" do
      other_active_branch.update_column(:active, false)

      expect(delete_branch.error).to eq(:last_active_branch)
      expect(Branch.exists?(branch.id)).to be(true)
    end

    it "requires a reason" do
      expect(delete_branch(reason: "").error).to eq(:reason_required)
      expect(Branch.exists?(branch.id)).to be(true)
    end

    it "refuses a user without manage_branches" do
      expect(delete_branch(actor: create(:user, business: business)).error).to eq(:not_authorized)
      expect(Branch.exists?(branch.id)).to be(true)
    end

    # Every branch owns a branch warehouse (2026-12-02): deletion is allowed
    # only while it is empty, and never cascades.
    describe "with its branch warehouse" do
      let(:product) { business.products.create!(name: "Soap", sku: "S-#{SecureRandom.hex(2)}", initial_cost_price: 0, average_cost_price: 0) }
      let!(:warehouse) do
        Branch.transaction { Inventory::BranchWarehouseProvisioning.provision!(branch: branch, actor: owner) }
      end

      def movement(direction, quantity)
        business.inventory_movements.create!(product: product, warehouse: warehouse, direction: direction,
                                             reason: "adjustment", quantity: quantity, unit_cost: 1, occurred_on: Date.current)
      end

      it "deletes the branch together with its empty warehouse, both audited" do
        expect(delete_branch).to be_ok
        expect(Branch.exists?(branch.id)).to be(false)
        expect(Warehouse.exists?(warehouse.id)).to be(false)
        expect(AuditLog.where(auditable_type: "Warehouse", auditable_id: warehouse.id, action: "destroy").sole.metadata)
          .to include("source" => "branch_deletion", "reason" => "Created by mistake")
        expect(branch_audits("destroy")).to exist
      end

      it "refuses while the warehouse holds stock, saying why, and deletes nothing" do
        movement("in", 3)

        result = delete_branch
        expect(result.error).to eq(:warehouse_not_empty)
        expect(result.message).to include(I18n.t("inventory.warehouses.references.stock_on_hand"))
        expect(Branch.exists?(branch.id)).to be(true)
        expect(Warehouse.exists?(warehouse.id)).to be(true)
        expect(InventoryMovement.where(warehouse_id: warehouse.id).count).to eq(1)
        expect(branch_audits).to be_empty
      end

      it "refuses a warehouse with movement history even at zero on hand — history is never cascaded" do
        movement("in", 3)
        movement("out", 3)

        result = delete_branch
        expect(result.error).to eq(:warehouse_not_empty)
        expect(result.message).to include(I18n.t("inventory.warehouses.references.inventory_movements"))
        expect(InventoryMovement.where(warehouse_id: warehouse.id).count).to eq(2)
        expect(Warehouse.exists?(warehouse.id)).to be(true)
      end

      it "refuses a warehouse with only availability settings — any inventory record counts" do
        ProductWarehouseSetting.create!(product: product, warehouse: warehouse, status: "active")

        expect(delete_branch.error).to eq(:warehouse_not_empty)
        expect(Warehouse.exists?(warehouse.id)).to be(true)
      end

      it "keeps the empty warehouse when the branch itself has history (one transaction)" do
        with_history

        expect(delete_branch.error).to eq(:has_history)
        expect(Warehouse.exists?(warehouse.id)).to be(true)
        expect(AuditLog.where(auditable_type: "Warehouse", action: "destroy")).to be_empty
      end

      it "refuses an unauthorized user before touching the warehouse" do
        expect(delete_branch(actor: create(:user, business: business)).error).to eq(:not_authorized)
        expect(Warehouse.exists?(warehouse.id)).to be(true)
      end
    end
  end
end
