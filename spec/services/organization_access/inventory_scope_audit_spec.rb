require "rails_helper"
require "rake"

# The READ-ONLY deployment audit of inventory warehouse scopes: what each
# warehouse-scoped inventory permission of a saved role will reach — and which
# reach nothing (missing / invalid / empty / only-inactive scopes) — without
# assigning or changing anything.
RSpec.describe OrganizationAccess::InventoryScopeAudit do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:main)    { business.warehouses.create!(name: "Main", kind: "central") }
  let!(:shubra_wh) { business.warehouses.create!(name: "Shubra Store", kind: "branch", branch: shubra) }
  let!(:closed)  { business.warehouses.create!(name: "Closed", kind: "central").tap { _1.update_column(:status, "inactive") } }
  let(:other)    { create(:business) }
  let!(:other_owner) { create(:user, :owner, business: other) }

  def holder(role) = create(:user, business: role.business).tap { _1.update_column(:permission_role_id, role.id) }
  def entry(role, report = described_class.report) = report.find { _1.role_id == role.id }
  def status(role, permission) = entry(role).findings.find { _1.permission == permission }.status
  def rows = PermissionRoleWarehouseScope.order(:id).pluck(:permission_role_id, :permission, :warehouse_id)
  def snapshot = [ PermissionRole.order(:id).map { _1.attributes.except("updated_at") }, rows ]

  # A role saved before the scopes became mandatory: written to the columns, as
  # an old production row may be (no form can save it).
  def legacy_role!(permissions, scopes = {}, owning: business)
    inventory_role!(owning, name: "Legacy #{SecureRandom.hex(2)}", permissions: %w[view_employees]).tap do |r|
      r.update_columns(permissions: permissions, permission_scopes: scopes)
    end
  end

  it "classifies each scoped permission: Selected, Branch, missing, invalid, empty and only-inactive" do
    fine = inventory_role!(business, name: "Fine", permissions: %w[view_goods_receipts approve_goods_receipts],
                                     permission_scopes: { "approve_goods_receipts" => "branch_warehouse" }, warehouses: [ main, closed ])
    holder(fine).tap { create(:shift_assignment, user: _1, branch: shubra) }
    gaps = legacy_role!(%w[view_goods_receipts approve_goods_receipts view_stock_transfers view_stock_adjustments],
                        { "approve_goods_receipts" => "business", "view_stock_transfers" => "selected_warehouses",
                          "view_stock_adjustments" => "selected_warehouses" })
    PermissionRoleWarehouseScope.create!(business: business, permission_role_id: gaps.id, permission: "view_stock_adjustments", warehouse: closed)

    expect(status(fine, "view_goods_receipts")).to eq(:ok_selected)
    expect(entry(fine).findings.find { _1.permission == "view_goods_receipts" }).to have_attributes(warehouse_ids: [ main.id, closed.id ].sort,
                                                                                                     inactive_ids: [ closed.id ])
    expect(status(fine, "approve_goods_receipts")).to eq(:ok_branch)
    expect(entry(fine)).not_to be_needs_decision
    expect(entry(fine).warnings.join).to include("inactive warehouse")

    expect(status(gaps, "view_goods_receipts")).to eq(:missing)
    expect(status(gaps, "approve_goods_receipts")).to eq(:invalid)
    expect(status(gaps, "view_stock_transfers")).to eq(:selected_empty)
    expect(status(gaps, "view_stock_adjustments")).to eq(:selected_inactive)
    expect(entry(gaps)).to be_needs_decision
    expect(entry(gaps).gaps.map(&:permission)).to contain_exactly("view_goods_receipts", "approve_goods_receipts",
                                                                  "view_stock_transfers", "view_stock_adjustments")
    expect(entry(gaps).warnings.join).to include("does not pass validation")
  end

  it "agrees with the access the app actually grants: a gap reaches no warehouse" do
    gaps = legacy_role!(%w[view_goods_receipts], {})
    user = holder(gaps)
    expect(User.find(user.id).inventory_warehouse_ids(:view_goods_receipts)).to eq([])
    expect(entry(gaps).findings.first).to be_reaches_nothing
  end

  it "counts Branch Warehouse holders who get no warehouse today, and skips inactive users" do
    role = inventory_role!(business, name: "Branch", permissions: %w[view_stock_transfers],
                                     permission_scopes: { "view_stock_transfers" => "branch_warehouse" })
    holder(role).tap { create(:shift_assignment, user: _1, branch: shubra) }
    holder(role) # no shift
    holder(role).tap { _1.update_column(:active, false) }
    finding = entry(role).findings.first
    expect(finding).to have_attributes(status: :ok_branch, users_unresolved: 1)
    expect(entry(role).warnings.join).to include("1 holder(s) have no branch warehouse today")
  end

  it "ignores roles without warehouse-scoped inventory permissions and retired keys, and filters by business" do
    plain = inventory_role!(business, name: "HR", permissions: %w[view_employees])
    retired_only = legacy_role!(%w[view_employees view_inventory])
    foreign = legacy_role!(%w[view_goods_receipts], {}, owning: other)
    report = described_class.report
    expect(report.map(&:role_id)).not_to include(plain.id, retired_only.id)
    expect(report.map(&:role_id)).to include(foreign.id)
    mine = legacy_role!(%w[view_goods_receipts], {})
    filtered = described_class.report(business_ids: [ business.id ])
    expect(filtered.map(&:role_id)).to eq([ mine.id ])
    expect(filtered.map(&:role_id)).not_to include(foreign.id)
  end

  it "changes nothing — no role, scope value or Selected Warehouses row" do
    legacy_role!(%w[view_goods_receipts approve_goods_receipts], { "approve_goods_receipts" => "business" })
    inventory_role!(business, name: "Fine", permissions: %w[view_goods_receipts], warehouses: [ main ])
    before = snapshot
    expect { described_class.report }.not_to change(AuditLog, :count)
    expect(snapshot).to eq(before)
  end

  it "refuses the read-only run inside an open transaction (it must own its READ ONLY transaction)" do
    expect { described_class.read_only_report }.to raise_error(ArgumentError, /outside any open transaction/)
  end

  describe "the rake task" do
    before(:all) { Rails.application.load_tasks unless Rake::Task.task_defined?("organization_access:inventory_scopes:report") }

    it "prints the gaps through the read-only path, changing nothing" do
      gaps = legacy_role!(%w[view_goods_receipts], {})
      allow(described_class).to receive(:read_only_report) { |**kw| described_class.report(**kw) }
      before = snapshot
      task = Rake::Task["organization_access:inventory_scopes:report"]
      task.reenable
      expect { task.invoke }.to output(/role #{gaps.id} .*NEEDS DECISION.*NO ACCESS view_goods_receipts: missing/m).to_stdout
      expect(described_class).to have_received(:read_only_report)
      expect(snapshot).to eq(before)
    end
  end

  # 2026-12-01: an unset OPTIONAL scope (manage_products) is not a gap; a set
  # one is audited like any other.
  it "does not report an unset optional scope, and audits a set one" do
    unset = inventory_role!(business, name: "Catalogue", permissions: %w[view_products manage_products])
    expect(entry(unset).findings.map(&:permission)).to eq(%w[view_products])
    expect(entry(unset)).not_to be_needs_decision

    set = inventory_role!(business, name: "Catalogue scoped", permissions: %w[view_products manage_products],
                                    permission_scopes: { "manage_products" => "selected_warehouses" })
    expect(status(set, "manage_products")).to eq(:selected_empty)
    expect(entry(set)).to be_needs_decision
  end
end
