require "rails_helper"

# The frozen pre-redesign branch-access rules (main 7ad028ab), used only by the
# legacy branch-scope report. Each example mirrors a behaviour traced in the
# old code (file:line in LegacyBranchAccessRules' header).
RSpec.describe OrganizationAccess::LegacyBranchAccessRules do
  let(:context) do
    described_class::Context.new(branch_ids: [ 3, 4, 5, 6 ], area_manager_by_branch: { 3 => 17, 4 => 17, 5 => 17, 6 => 99 })
  end

  def holder(managed: [], area: [], shift: [], history: [])
    described_class::Holder.new(user_id: 1, managed_ids: managed, area_ids: area, shift_branch_ids: shift, history: history)
  end

  def reach(permission, scopes, holder) = described_class.reach(permission, scopes: scopes, holder: holder, context: context)

  describe "laundry permissions (BranchScope include_shift_assignments: true)" do
    it "branch = managed + today's shift branches — a receptionist reaches their shift branch" do
      r = reach("view_towel_balances", { "view_towel_balances" => "branch" }, holder(shift: [ 4 ]))
      expect(r).to have_attributes(kind: :branches, branch_ids: [ 4 ])
      expect(r.reason).to include("shift")
    end

    it "area = area-managed + every branch sharing an area manager with the shift branch" do
      r = reach("confirm_towel_receipt", { "confirm_towel_receipt" => "area" }, holder(shift: [ 4 ]))
      expect(r.branch_ids).to eq([ 3, 4, 5 ])
    end

    it "falls through an unset create_towel_transfers to view_towel_balances" do
      r = reach("create_towel_transfers", { "view_towel_balances" => "branch" }, holder(shift: [ 5 ]))
      expect(r).to have_attributes(kind: :branches, branch_ids: [ 5 ])
      expect(r.reason).to include("via view_towel_balances")
    end

    it "business = every branch" do
      expect(reach("create_towel_transfers", { "create_towel_transfers" => "business" }, holder).kind).to eq(:all)
    end
  end

  describe "view_daily_reconciliation" do
    it "unset = every reconciliation (fail-open)" do
      expect(reach("view_daily_reconciliation", {}, holder(managed: [ 3 ])).kind).to eq(:all_fail_open)
    end

    it "branch with no managed branch = own shift days only, keeping each assignment's dates (an ended one included)" do
      history = [ { branch_id: 4, effective_from: Date.new(2026, 1, 1), effective_to: Date.new(2026, 1, 31) },
                  { branch_id: 5, effective_from: Date.new(2026, 2, 1), effective_to: nil },
                  { branch_id: 42, effective_from: Date.new(2026, 1, 1), effective_to: nil } ] # another business
      r = reach("view_daily_reconciliation", { "view_daily_reconciliation" => "branch" }, holder(shift: [ 5 ], history: history))
      expect(r.kind).to eq(:own_shift_days)
      expect(r.own_days).to eq(history.first(2))
      expect(r.branch_ids).to eq([ 4, 5 ])
    end

    it "branch with a managed branch = that branch, without own days" do
      r = reach("view_daily_reconciliation", { "view_daily_reconciliation" => "branch" }, holder(managed: [ 3 ], history: [ { branch_id: 4 } ]))
      expect(r).to have_attributes(kind: :branches, branch_ids: [ 3 ])
    end
  end

  describe "deposit balances and bank disputes" do
    it "an unset scope = every record (fail-open)" do
      expect(reach("settle_remaining_deposit_balance", {}, holder).kind).to eq(:all_fail_open)
    end

    it "a scope that resolves to no branch = every record (fail-open)" do
      r = reach("manage_bank_disputes", { "manage_bank_disputes" => "branch" }, holder)
      expect(r.kind).to eq(:all_fail_open)
    end

    it "a managed branch = that branch" do
      r = reach("settle_remaining_deposit_balance", { "settle_remaining_deposit_balance" => "branch" }, holder(managed: [ 5 ]))
      expect(r).to have_attributes(kind: :branches, branch_ids: [ 5 ])
    end
  end

  describe "everything else" do
    it "unset = managed + area-managed (no shift branches)" do
      r = reach("view_employees", {}, holder(managed: [ 5 ], area: [ 3, 4 ], shift: [ 6 ]))
      expect(r.branch_ids).to eq([ 3, 4, 5 ])
    end

    it "an unset create_expenses falls through to view_expenses' scope" do
      r = reach("create_expenses", { "view_expenses" => "business" }, holder)
      expect(r.kind).to eq(:all)
      expect(r.reason).to include("via view_expenses")
    end

    it "self = own records only; legacy aliases are read as before; unknown values fell back to the default" do
      expect(reach("view_payroll", { "view_payroll" => "self_only" }, holder(managed: [ 3 ])).branch_ids).to eq([])
      expect(reach("view_payroll", { "view_payroll" => "business_wide" }, holder).kind).to eq(:all)
      expect(reach("view_payroll", { "view_payroll" => "galaxy" }, holder(managed: [ 3 ])).branch_ids).to eq([ 3 ])
    end

    it "flags permissions whose scope no old check read" do
      expect(reach("void_till_deposit", { "void_till_deposit" => "branch" }, holder).kind).to eq(:no_effect)
    end
  end

  it "makes no query (pure: every input is plain data)" do
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      reach("view_daily_reconciliation", { "view_daily_reconciliation" => "branch" }, holder(history: [ { branch_id: 4 } ]))
      reach("create_towel_transfers", { "view_towel_balances" => "area" }, holder(shift: [ 4 ]))
    end
    expect(queries).to be_empty
  end
end
