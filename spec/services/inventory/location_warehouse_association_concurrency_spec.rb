require "rails_helper"

# The Location ↔ Warehouse association under real concurrency — TWO database
# connections race to link the SAME warehouse with two locations, two
# warehouses with the SAME location, and to CREATE a warehouse for the same
# location. Exactly one wins each race; the loser is refused clearly (the
# association is immutable, R-e: never replaced); the committed state never
# holds a double association or a second warehouse.
#
# Not transactional: refuses to start unless the test database is empty and
# truncates every table afterwards (the harness of
# spec/services/inventory/stock_transfer_concurrency_spec.rb).
RSpec.describe "Location warehouse association (two connections)" do
  self.use_transactional_tests = false

  def self.data_tables(conn) = conn.tables - %w[schema_migrations ar_internal_metadata]

  before do
    @guard_passed = false
    conn  = ActiveRecord::Base.connection
    dirty = self.class.data_tables(conn).select do |table|
      conn.select_value("SELECT EXISTS (SELECT 1 FROM #{conn.quote_table_name(table)})")
    end
    raise "test database not empty (#{dirty.first(5).join(', ')}…): refusing to run a truncating spec" if dirty.any?

    @guard_passed = true
  end

  after do
    errors = []
    survivors = (@threads || []).reject do |thread|
      thread.join(10)
    rescue StandardError => e
      errors << e
      true
    end
    survivors.each(&:kill)
    check = ConcurrencyConnectionCheck.call if survivors.empty?
    problems = survivors.map { |t| "worker still alive: #{t.inspect}" } + Array(check&.blocking)
    if @guard_passed && problems.empty?
      conn = ActiveRecord::Base.connection
      conn.truncate_tables(*self.class.data_tables(conn))
    end
    problems.concat(Array(check&.leaks))
    raise "concurrency cleanup: #{problems.join('; ')}" if problems.any?
  end

  let!(:business) { create(:business) }
  let!(:admin)    { user_with_stock_permissions(business, :manage_branches) }
  let!(:shubra)   { create(:branch, business: business, name: "Shubra") }
  let!(:nasr)     { create(:branch, business: business, name: "Nasr") }
  let!(:central)  { business.warehouses.create!(name: "Central", kind: "central") }
  let!(:spare)    { business.warehouses.create!(name: "Spare", kind: "central") }

  # Both workers start together (a barrier), each on its own connection.
  def race(*calls, actor_id: admin.id)
    ready = Concurrent::CyclicBarrier.new(calls.size)
    @threads = calls.map do |branch, warehouse|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true) do
          actor = User.find(actor_id)
          service = Inventory::LocationWarehouseAssociation.new(actor: actor)
          ready.wait(10)
          if warehouse == :new
            service.create_for(branch_id: branch.id)
          else
            service.call(branch_id: branch.id, warehouse_id: warehouse.id)
          end
        end
      end.tap { |t| t.report_on_exception = false }
    end
    @threads.map { |t| t.join(15)&.value || raise("worker did not finish") }
  end

  it "associates one warehouse with only one of two locations" do
    results = race([ shubra, central ], [ nasr, central ])

    expect(results.count(&:ok?)).to eq(1)
    expect(results.reject(&:ok?).map(&:code)).to eq([ :warehouse_taken ])
    expect(Warehouse.where(associated_branch_id: [ shubra.id, nasr.id ]).pluck(:id)).to eq([ central.id ])
    expect(AuditLog.where(action: "associate_location").count).to eq(1)
  end

  it "leaves one location with exactly one warehouse when two are chosen at once" do
    results = race([ shubra, central ], [ shubra, spare ])

    expect(results.count(&:ok?)).to eq(1) # serialized; the second is refused, never a replacement
    expect(results.reject(&:ok?).map(&:code)).to eq([ :location_has_warehouse ])
    expect(Warehouse.where(associated_branch_id: shubra.id).count).to eq(1)
    expect(AuditLog.where(action: "associate_location").count).to eq(1)
  end

  it "creates exactly one warehouse when two creations for one location race" do
    creator = user_with_stock_permissions(business, :manage_branches, :manage_inventory)
    results = race([ shubra, :new ], [ shubra, :new ], actor_id: creator.id)

    expect(results.count(&:ok?)).to eq(1)
    expect(results.reject(&:ok?).map(&:code)).to eq([ :location_has_warehouse ])
    expect(Warehouse.where(associated_branch_id: shubra.id).count).to eq(1)
    expect(Warehouse.count).to eq(3)
    expect(AuditLog.where(auditable_type: "Warehouse", action: "create").count).to eq(1)
  end

  it "never lets a creation and a legacy link both land on one location" do
    creator = user_with_stock_permissions(business, :manage_branches, :manage_inventory)
    results = race([ shubra, :new ], [ shubra, central ], actor_id: creator.id)

    expect(results.count(&:ok?)).to eq(1)
    expect(Warehouse.where(associated_branch_id: shubra.id).count).to eq(1)
  end
end
