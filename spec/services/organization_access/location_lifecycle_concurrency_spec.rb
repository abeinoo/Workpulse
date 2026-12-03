require "rails_helper"

# The Location lifecycle and the optional Location ↔ Warehouse association
# under real concurrency — TWO database connections. The first operation is
# paused (blocking Queue handshake, no sleeps) inside its transaction while it
# holds its locks; the competing one is started and observed waiting on a lock
# (pg_stat_activity). Each example asserts the SAFE outcome: no deadlock, a
# location is never deleted with a warehouse associated, never two warehouses
# with the same name. (Locations redesign, 2026-12-03: a location no longer
# provisions or deletes warehouses, so the provisioning races are gone.)
#
# Lock order exercised: business -> branch -> warehouse, everywhere —
# OrganizationAccess::CreateBranch / UpdateBranch / DeleteBranch and
# Inventory::LocationWarehouseAssociation. No path inverts it.
#
# Not transactional: refuses to start unless the test database is empty and
# truncates every table afterwards — the harness of
# spec/services/inventory/stock_count_concurrency_spec.rb.
RSpec.describe "Location lifecycle and warehouse association concurrency (two connections)" do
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
    (@releases || []).each { |release| 2.times { release << true } }
    survivors, worker_errors = shut_down_workers

    problems = []
    problems << "worker thread(s) still alive after shutdown: #{survivors.map(&:inspect).join(', ')}" if survivors.any?
    connection_check = ConcurrencyConnectionCheck.call if survivors.empty?
    problems.concat(connection_check.blocking) if connection_check

    truncated = @guard_passed && problems.empty?
    if truncated
      conn = ActiveRecord::Base.connection
      conn.truncate_tables(*self.class.data_tables(conn))
    end

    problems.concat(connection_check.leaks) if connection_check
    problems.concat(worker_errors.map { |error| "worker raised #{error.class}: #{error.message}" })
    raise "concurrency cleanup: #{problems.join('; ')}#{' — truncation SKIPPED' unless truncated}" if problems.any?
  end

  def shut_down_workers
    errors  = []
    threads = @threads || []
    join = lambda do |thread, seconds|
      thread.join(seconds)
    rescue StandardError => e
      errors << e
      thread
    end

    completed = false
    begin
      survivors = threads.reject { |thread| join.call(thread, 10) }
      survivors.each(&:kill)
      survivors = survivors.reject { |thread| join.call(thread, 5) }
      completed = true
    ensure
      threads.select(&:alive?).each { |thread| thread.kill && join.call(thread, 5) } unless completed
    end
    [ survivors, errors ]
  end

  def on_other_connection(&block)
    Thread.new { ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true, &block) }
          .tap { |t| t.report_on_exception = false }
          .tap { |t| (@threads ||= []) << t }
  end

  def wait_for(queue) = Timeout.timeout(10) { queue.pop }
  def result_of(thread) = thread.join(10)&.value || raise("operation did not finish")

  def wait_until_lock_waits(fragment)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
    loop do
      query = ActiveRecord::Base.connection.select_value(<<~SQL)
        SELECT query FROM pg_stat_activity
        WHERE datname = current_database() AND pid <> pg_backend_pid()
          AND wait_event_type = 'Lock' AND query ILIKE #{ActiveRecord::Base.connection.quote("%#{fragment}%")}
        LIMIT 1
      SQL
      return query if query
      raise "no backend waited on a lock for #{fragment} within 10 s" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      Thread.pass
    end
  end

  def handshake
    reached = Queue.new
    release = Queue.new
    @releases = (@releases || []) << release
    [ reached, release ]
  end

  # Pauses the first warehouse audit write — i.e. after the warehouse INSERT,
  # before COMMIT, while every lock of that operation is held.
  def pause_first_warehouse_audit
    reached, release = handshake
    calls = 0
    allow_any_instance_of(Inventory::WarehouseManager).to receive(:log_audit!).and_wrap_original do |original, **kwargs|
      calls += 1
      if calls == 1
        reached << true
        release.pop
      end
      original.call(**kwargs)
    end
    [ reached, release ]
  end

  # Pauses the first Branch#save after it wrote (branch row locked, not committed).
  def pause_first_branch_save
    reached, release = handshake
    calls = 0
    allow_any_instance_of(Branch).to receive(:save).and_wrap_original do |original, *args, **kwargs|
      saved = original.call(*args, **kwargs)
      calls += 1
      if calls == 1
        reached << true
        release.pop
      end
      saved
    end
    [ reached, release ]
  end

  # Created eagerly on the main connection — nothing is built inside a worker.
  let!(:business)  { create(:business) }
  let!(:admin)     { user_with_stock_permissions(business, :manage_branches, name: "Branch admin") }
  let!(:admin2)    { user_with_stock_permissions(business, :manage_branches, name: "Branch admin 2") }
  # Creating a warehouse requires manage_inventory (2026-11-27).
  let!(:inventory) { user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_inventory, name: "Inventory") }
  let!(:laundry)   { create(:branch, business: business, name: "Wash", branch_type: "laundry") }
  let!(:sales)     { create(:branch, business: business, name: "Nasr", branch_type: "sales") }

  def update_branch(branch_id, actor, **attributes)
    OrganizationAccess::UpdateBranch.new(branch_id, actor: actor, attributes: attributes.transform_keys(&:to_s)).call
  end

  def warehouse_audits = AuditLog.where(auditable_type: "Warehouse", action: "create")

  # 2026-12-03: a warehouse is created only from a Location (the association
  # service, which locks business -> location first), so two creations in one
  # business are serialized by the business lock; the name lock and the
  # uniqueness validation still decide the name.
  it "two simultaneous creations of the same warehouse name, for two locations, leave one", :aggregate_failures do
    creator = user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_inventory, :manage_branches, name: "Creator")
    create_for = lambda do |location, name|
      Inventory::LocationWarehouseAssociation.new(actor: User.find(creator.id))
                                             .call(branch_id: location.id, warehouse_id: OrganizationAccess::LocationWarehouse::NEW_OPTION,
                                                   new_warehouse_name: name)
    end
    reached, release = pause_first_warehouse_audit

    first  = on_other_connection { create_for.call(laundry, "Main") }
    wait_for(reached)
    second = on_other_connection { create_for.call(sales, "MAIN") }
    expect(wait_until_lock_waits("businesses")).to be_present

    release << true
    expect(result_of(first)).to be_ok
    expect(result_of(second).code).to eq(:name_taken)
    expect(Warehouse.where("LOWER(name) = 'main'").pluck(:associated_branch_id)).to eq([ laundry.id ])
    expect(Warehouse.where(associated_branch_id: sales.id)).to be_empty
  end

  it "names PostgreSQL considers equal share one effective name lock (review finding C2)", :aggregate_failures do
    business_id = business.id
    reached, release = handshake

    holder = on_other_connection do
      Warehouse.transaction do
        Warehouse.connection.execute("SELECT pg_advisory_xact_lock(#{Warehouse.name_lock_key_sql(business_id, 'ÄRZTE Lager')})")
        reached << true
        release.pop
      end
      :released
    end
    wait_for(reached)

    conn = ActiveRecord::Base.connection
    try_lock = lambda do |name, for_business = business_id|
      conn.select_value("SELECT pg_try_advisory_xact_lock(#{Warehouse.name_lock_key_sql(for_business, name)})")
    end
    # "Equal" is whatever the uniqueness validation's LOWER() says in THIS
    # database's collation (the test database is collation C, where LOWER()
    # folds ASCII only) — the lock must agree with it exactly, either way.
    db_equal = ->(name) { conn.select_value("SELECT LOWER(#{conn.quote(name)}) = LOWER(#{conn.quote('ÄRZTE Lager')})") }

    %w[Ärzte\ LAGER Ärzte\ lager ärzte\ lager ärzte\ LAGER].each do |name|
      # Equal to the held name -> the same lock (cannot be taken); different -> a free lock.
      expect(try_lock.call(name)).to eq(!db_equal.call(name)), "#{name}: db_equal=#{db_equal.call(name)}"
    end
    expect(db_equal.call("Ärzte LAGER")).to be(true) # at least one equal pair is exercised in every collation
    expect(try_lock.call("ÄRZTE Lager", business_id + 1)).to be(true) # another business: another lock

    release << true
    expect(result_of(holder)).to eq(:released)
  end

  let!(:central) { business.warehouses.create!(name: "Central", kind: "central") }

  def associate(branch_id, warehouse_id, actor = admin2)
    Inventory::LocationWarehouseAssociation.new(actor: User.find(actor.id)).call(branch_id: branch_id, warehouse_id: warehouse_id)
  end

  def delete_branch(branch_id) = OrganizationAccess::DeleteBranch.new(branch_id, actor: User.find(admin.id), reason: "never used").call

  # Pauses the first Branch#destroy after it ran (row deleted, not committed).
  def pause_first_branch_destroy
    reached, release = handshake
    calls = 0
    allow_any_instance_of(Branch).to receive(:destroy).and_wrap_original do |original, *args, **kwargs|
      destroyed = original.call(*args, **kwargs)
      calls += 1
      if calls == 1
        reached << true
        release.pop
      end
      destroyed
    end
    [ reached, release ]
  end

  # Pauses the first association audit write (column written, not committed).
  def pause_first_association_audit
    reached, release = handshake
    calls = 0
    allow_any_instance_of(Inventory::LocationWarehouseAssociation).to receive(:log_audit!).and_wrap_original do |original, **kwargs|
      calls += 1
      if calls == 1
        reached << true
        release.pop
      end
      original.call(**kwargs)
    end
    [ reached, release ]
  end

  it "DeleteBranch holding its locks makes an association wait, which then finds no location", :aggregate_failures do
    spare = create(:branch, business: business, name: "Never used", branch_type: "other")
    reached, release = pause_first_branch_destroy

    deletion = on_other_connection { delete_branch(spare.id) }
    wait_for(reached)
    association = on_other_connection { associate(spare.id, central.id) }
    expect(wait_until_lock_waits("businesses")).to be_present

    release << true
    expect(result_of(deletion)).to be_ok
    expect(result_of(association).code).to eq(:location_not_found)
    expect(central.reload.associated_branch_id).to be_nil
    expect(Branch.exists?(spare.id)).to be(false)
  end

  it "an association holding its locks makes DeleteBranch wait; the deletion is then refused, nothing deleted", :aggregate_failures do
    spare = create(:branch, business: business, name: "Never used", branch_type: "other")
    reached, release = pause_first_association_audit

    association = on_other_connection { associate(spare.id, central.id) }
    wait_for(reached)
    deletion = on_other_connection { delete_branch(spare.id) }
    expect(wait_until_lock_waits("businesses")).to be_present

    release << true
    expect(result_of(association)).to be_ok
    refused = result_of(deletion)
    expect(refused.error).to eq(:warehouse_blocks_deletion)
    expect(refused.message).to include("Central")
    expect(Branch.exists?(spare.id)).to be(true)
    expect(central.reload.associated_branch_id).to eq(spare.id)
  end

  it "a location edit holding its locks makes an association of the same location wait — no deadlock", :aggregate_failures do
    branch_id = sales.id
    reached, release = pause_first_branch_save

    edit = on_other_connection { update_branch(branch_id, User.find(admin.id), name: "Nasr 2") }
    wait_for(reached)
    association = on_other_connection { associate(branch_id, central.id) }
    expect(wait_until_lock_waits("businesses")).to be_present

    release << true
    expect(result_of(edit)).to be_ok
    expect(result_of(association)).to be_ok
    expect(Warehouse.where(associated_branch_id: branch_id).pluck(:name)).to eq([ "Central" ])
    expect(Branch.find(branch_id).name).to eq("Nasr 2")
  end

  it "creating a location never creates a warehouse, even under concurrent creations", :aggregate_failures do
    create = ->(name) { OrganizationAccess::CreateBranch.new(actor: User.find(admin.id), attributes: { "name" => name, "branch_type" => "sales", "address" => "x" }).call }
    first  = on_other_connection { create.("North") }
    second = on_other_connection { create.("South") }
    expect([ result_of(first), result_of(second) ]).to all(be_ok)
    expect(Warehouse.where(business_id: business.id).pluck(:name)).to eq([ "Central" ])
  end
end
