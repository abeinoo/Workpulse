require "rails_helper"

# A branch manager change — replaced, removed, assigned, account deactivated,
# branch deactivated or reclassified from sales — is recorded atomically with
# the change in a fail-closed "branch_manager_change" audit entry. Managing a
# branch gives no inventory warehouse access (that comes only from a role's
# explicit warehouse scopes, 2026-11-27), so nothing is granted or revoked.
RSpec.describe OrganizationAccess::BranchManagerLifecycle do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:shubra_wh) { business.warehouses.create!(name: "Shubra WH", kind: "branch", branch: shubra) }
  let(:previous_manager) { create(:user, business: business) }
  let(:new_manager)      { create(:user, business: business) }

  before { shubra.update_column(:branch_manager_id, previous_manager.id) }

  def changes_logged = AuditLog.where(auditable: shubra, action: described_class::ACTION).order(:id)
  def update_branch(attributes) = OrganizationAccess::UpdateBranch.new(shubra.id, actor: owner, attributes: attributes).call

  describe "manager replaced" do
    before { expect(update_branch("branch_manager_id" => new_manager.id)).to be_ok }

    it "records the change with branch, previous and new manager and the actor — and no warehouse data" do
      entry = changes_logged.last
      expect(entry.actor_id).to eq(owner.id)
      expect(entry.changes_json).to eq("branch_manager_id" => [ previous_manager.id, new_manager.id ])
      expect(entry.metadata).to include("branch_id" => shubra.id, "branch_name" => "Shubra", "change_type" => "manager_replaced",
                                        "previous_manager_id" => previous_manager.id, "new_manager_id" => new_manager.id)
      expect(entry.metadata).not_to have_key("revoked_warehouse_assignment")
    end

    it "gives neither manager any warehouse access" do
      expect(new_manager.reload.inventory_warehouse_ids(:view_products)).to eq([])
      expect(previous_manager.reload.inventory_warehouse_ids(:view_products)).to eq([])
    end
  end

  it "records a removed manager" do
    expect(update_branch("branch_manager_id" => "")).to be_ok
    expect(changes_logged.last.metadata).to include("change_type" => "manager_removed", "new_manager_id" => nil)
  end

  it "records a manager assigned to a branch without one" do
    nasr_manager = create(:user, business: business)
    expect(OrganizationAccess::UpdateBranch.new(nasr.id, actor: owner, attributes: { "branch_manager_id" => nasr_manager.id }).call).to be_ok
    expect(AuditLog.where(auditable: nasr, action: described_class::ACTION).last.metadata).to include("change_type" => "manager_assigned")
  end

  describe "manager account deactivated" do
    it "records it through the status toggle and keeps the branch's manager link" do
      OrganizationAccess::Accounts.toggle_active!(actor: owner, user: previous_manager)
      expect(changes_logged.last.metadata).to include("change_type" => "manager_deactivated", "previous_manager_id" => previous_manager.id)
      expect(shubra.reload.branch_manager_id).to eq(previous_manager.id)
    end

    it "records it through the employee form's status field" do
      OrganizationAccess::Accounts.stage(actor: owner, user: previous_manager, attributes: { "active" => "0" })
      previous_manager.save!
      expect(changes_logged.last.metadata).to include("change_type" => "manager_deactivated")
    end

    it "records nothing for a deactivation nobody is attributed with (console / system save)" do
      previous_manager.update!(active: false)
      expect(changes_logged).to be_empty
    end
  end

  it "records a deactivated branch next to the deactivation itself" do
    expect(OrganizationAccess::DeactivateBranch.new(shubra.id, actor: owner, reason: "Closed").call).to be_ok
    expect(changes_logged.last.metadata).to include("change_type" => "branch_deactivated", "previous_manager_id" => previous_manager.id)
    expect(AuditLog.where(auditable: shubra, action: "deactivate")).to exist
  end

  it "records a branch reclassified from sales with both types" do
    expect(update_branch("branch_type" => "headquarters")).to be_ok
    expect(changes_logged.last.metadata).to include("change_type" => "branch_reclassified",
                                                    "previous_branch_type" => "sales", "new_branch_type" => "headquarters")
  end

  it "rolls the branch change back when its audit entry cannot be written" do
    allow(AuditLog).to receive(:create!).and_wrap_original do |original, *args, **kwargs|
      raise ActiveRecord::RecordInvalid, AuditLog.new if kwargs[:action] == described_class::ACTION

      original.call(*args, **kwargs)
    end

    expect(update_branch("branch_manager_id" => new_manager.id)).not_to be_ok
    expect(shubra.reload.branch_manager_id).to eq(previous_manager.id)
    expect(changes_logged).to be_empty
  end
end
