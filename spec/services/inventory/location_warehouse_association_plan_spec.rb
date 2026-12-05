require "rails_helper"
require "rake"

# Locations redesign — the READ-ONLY association rollout plan and its gated
# apply step (docs/inventory/location_warehouse_rollout.md).
RSpec.describe Inventory::LocationWarehouseAssociationPlan do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:wash)    { create(:branch, business: business, name: "Wash", branch_type: "laundry") }
  let!(:hq)      { create(:branch, business: business, name: "HQ", branch_type: "headquarters") }
  let!(:closed)  { create(:branch, business: business, name: "Closed", branch_type: "sales").tap { |b| b.update_column(:active, false) } }
  let!(:shubra_wh) { branch_warehouse_for(shubra, name: "Shubra – المخزن") }
  let!(:nasr_wh)   { branch_warehouse_for(nasr, name: "Nasr – المخزن") }
  let!(:closed_wh) { branch_warehouse_for(closed, name: "Closed – المخزن") }
  let!(:central)   { business.warehouses.create!(name: "Central", kind: "central") }
  let!(:legacy)    { business.warehouses.create!(name: "Old store") }
  let!(:product)   { business.products.create!(name: "Soap", sku: "S-1", initial_cost_price: 1, average_cost_price: 1) }

  before do
    business.inventory_movements.create!(product: product, warehouse: shubra_wh, direction: "in", reason: "opening_balance",
                                         quantity: 12, unit_cost: 1, occurred_on: Date.current)
    Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: nasr.id, warehouse_id: nasr_wh.id)
    other.warehouses.create!(name: "Foreign", kind: "central")
  end

  def plan = described_class.new(actor: User.find(owner.id))
  def entry(branch) = plan.entries.find { |e| e.location.id == branch.id }

  it "classifies every location with one proposal, never a guess" do
    expect(entry(shubra)).to have_attributes(status: "PROPOSED", proposed: shubra_wh, on_hand: 12, movement_count: 1)
    expect(entry(nasr)).to have_attributes(status: "ALREADY_ASSOCIATED", proposed: nil)
    expect(entry(wash).status).to eq("REQUIRES_MANUAL_REVIEW") # Laundry without a warehouse
    expect(entry(hq)).to have_attributes(status: "NO_WAREHOUSE", proposed: nil)
    expect(entry(closed).status).to eq("REQUIRES_MANUAL_REVIEW") # inactive location
  end

  it "lists central and unclassified warehouses for manual review — never proposed by name" do
    business.warehouses.create!(name: "Wash", kind: "central") # same name as a location: still not proposed
    expect(plan.unattached.map { |u| u.warehouse.name }).to contain_exactly("Central", "Old store", "Wash")
    expect(entry(wash).proposed).to be_nil
  end

  it "flags a location named by retired supply links for manual review instead of proposing" do
    ActiveRecord::Base.connection.execute(
      "INSERT INTO warehouse_branch_supplies (business_id, warehouse_id, branch_id, active, created_at, updated_at) " \
      "VALUES (#{business.id}, #{central.id}, #{hq.id}, true, NOW(), NOW())"
    )
    expect(entry(hq)).to have_attributes(status: "REQUIRES_MANUAL_REVIEW", proposed: nil)
    expect(entry(hq).legacy_candidates).to eq([ central ])
  end

  it "writes nothing" do
    expect { plan.entries && plan.unattached }.not_to change { [ Warehouse.pluck(:id, :associated_branch_id, :kind, :branch_id).sort, AuditLog.count ] }
  end

  it "refuses an actor who does not manage locations" do
    viewer = user_with_stock_permissions(business, *inventory_viewer_permissions)
    expect { described_class.new(actor: viewer) }.to raise_error(described_class::Refused)
  end

  describe "#apply!" do
    it "associates only the PROPOSED locations listed, audited; refuses the others without writing" do
      outcomes = plan.apply!(location_ids: [ shubra.id, nasr.id, hq.id, closed.id ])

      expect(outcomes.map { |o| [ o.location_id, o.status ] })
        .to eq([ [ shubra.id, "ASSOCIATED" ], [ nasr.id, "SKIPPED" ], [ hq.id, "FAILED" ], [ closed.id, "FAILED" ] ])
      expect(shubra_wh.reload.associated_branch_id).to eq(shubra.id)
      expect(closed_wh.reload.associated_branch_id).to be_nil
      expect(AuditLog.where(action: "associate_location", auditable_id: shubra_wh.id)).to exist
    end

    it "refuses another business's location ids" do
      foreign = create(:branch, business: other)
      expect(plan.apply!(location_ids: [ foreign.id ]).sole.status).to eq("FAILED")
    end
  end

  describe "the rake tasks" do
    before(:all) do
      Rails.application.load_tasks if Rake::Task.tasks.none? { |t| t.name == "inventory:location_warehouses:plan" }
    end

    def run(task, env)
      env.each { |k, v| ENV[k] = v }
      Rake::Task[task].reenable
      capture = StringIO.new
      $stdout = capture
      Rake::Task[task].invoke
      capture.string
    ensure
      $stdout = STDOUT
      env.each_key { |k| ENV.delete(k) }
    end

    it "plan prints every location and writes nothing" do
      output = nil
      expect { output = run("inventory:location_warehouses:plan", "ACTOR_ID" => owner.id.to_s) }.not_to change(AuditLog, :count)
      expect(output).to include("PROPOSED", "Shubra", "NOTHING WAS WRITTEN.")
      expect(output).not_to include("Foreign")
    end

    it "apply is a dry run without EXECUTE=1, and refuses an unapproved business" do
      expect { run("inventory:location_warehouses:apply", "ACTOR_ID" => owner.id.to_s, "APPROVED_BUSINESS_IDS" => business.id.to_s,
                                                          "LOCATION_IDS" => shubra.id.to_s) }.not_to change(AuditLog, :count)
      expect(shubra_wh.reload.associated_branch_id).to be_nil
      expect { run("inventory:location_warehouses:apply", "ACTOR_ID" => owner.id.to_s, "APPROVED_BUSINESS_IDS" => other.id.to_s,
                                                          "LOCATION_IDS" => shubra.id.to_s, "EXECUTE" => "1") }.to raise_error(SystemExit)
      expect(shubra_wh.reload.associated_branch_id).to be_nil
    end

    it "apply with EXECUTE=1 associates the approved proposals" do
      run("inventory:location_warehouses:apply", "ACTOR_ID" => owner.id.to_s, "APPROVED_BUSINESS_IDS" => business.id.to_s,
                                                 "LOCATION_IDS" => shubra.id.to_s, "EXECUTE" => "1")
      expect(shubra_wh.reload.associated_branch_id).to eq(shubra.id)
    end
  end
end
