require "rails_helper"

# Rollout step 1: a read-only review of every unclassified warehouse — its
# stock, history and the branches without a warehouse it may belong to. It
# never decides and never writes.
RSpec.describe Inventory::WarehouseClassificationPlan do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:laundry) { create(:branch, business: business, name: "Dry Clean", branch_type: "laundry") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr City", branch_type: "sales") }
  let!(:nasr2)   { create(:branch, business: business, name: "Nasr City 2", branch_type: "sales") }
  let!(:closed)  { create(:branch, business: business, name: "Old Town", branch_type: "sales").tap { |b| b.update_column(:active, false) } }
  let!(:product) { business.products.create!(name: "Soap", sku: "S-1", initial_cost_price: 1, average_cost_price: 1) }

  let!(:dry_clean_store) { business.warehouses.create!(name: "Dry-Clean store") }
  let!(:nasr_store)      { business.warehouses.create!(name: "NASR CITY") }
  let!(:old_town_store)  { business.warehouses.create!(name: "Old Town") }
  let!(:mystery)         { business.warehouses.create!(name: "Basement") }

  before do
    business.warehouses.create!(name: "Central", kind: "central")       # classified: not listed
    other.warehouses.create!(name: "Dry Clean (other business)")         # another business: not listed
    InventoryMovement.create!(business: business, product: product, warehouse: dry_clean_store, direction: "in",
                              reason: "opening_balance", quantity: 7, unit_cost: 1, occurred_on: Date.current)
  end

  def entries(actor: owner) = described_class.new(actor: actor).entries.index_by(&:warehouse_id)

  it "lists only the business's unclassified warehouses" do
    expect(entries.keys).to contain_exactly(dry_clean_store.id, nasr_store.id, old_town_store.id, mystery.id)
  end

  it "proposes a single matching branch for confirmation, with the warehouse's stock and history" do
    entry = entries[dry_clean_store.id]
    expect(entry).to have_attributes(status: "SINGLE_CANDIDATE", on_hand_quantity: 7, movement_count: 1)
    expect(entry.candidates.map(&:id)).to eq([ laundry.id ])
  end

  it "never guesses between several matching branches" do
    expect(entries[nasr_store.id]).to have_attributes(status: "AMBIGUOUS")
    expect(entries[nasr_store.id].candidates.map(&:id)).to contain_exactly(nasr.id, nasr2.id)
  end

  it "offers no inactive branch and no branch that already has a warehouse" do
    business.warehouses.create!(name: "Dry Clean – المخزن", kind: "branch", branch: laundry)

    expect(entries[old_town_store.id]).to have_attributes(status: "NO_CANDIDATE", candidates: [])
    expect(entries[dry_clean_store.id]).to have_attributes(status: "NO_CANDIDATE")
  end

  it "reports a warehouse no branch matches for manual review" do
    expect(entries[mystery.id]).to have_attributes(status: "NO_CANDIDATE", candidates: [])
  end

  it "writes nothing" do
    writes = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      writes << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)/i)
    end
    entries
    ActiveSupport::Notifications.unsubscribe(subscriber)
    expect(writes).to be_empty
  end

  it "refuses an actor who may not see the branches" do
    clerk = user_with_stock_permissions(business, *inventory_viewer_permissions)
    expect { entries(actor: clerk) }.to raise_error(described_class::Refused)
  end

  it "matches names ignoring case, punctuation and the warehouse suffix" do
    expect(described_class.matches?("Dry-Clean – المخزن", "dry clean")).to be(true)
    expect(described_class.matches?("Basement", "Dry Clean")).to be(false)
    expect(described_class.matches?("AB", "AB")).to be(false) # too short to trust
  end
end
