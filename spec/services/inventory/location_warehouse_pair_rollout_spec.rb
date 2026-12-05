require "rails_helper"
require "rake"

# P0 — explicit-pairs rollout of the Location ↔ Warehouse link
# (docs/architecture/warehouse-location-canonical-link.md, decision Q3).
# Fixture mirrors the Development shape: three Sales Locations owning one
# warehouse each (unlinked), a Laundry Location and a warehouse-type Location
# with central warehouses already linked, an unlinked central warehouse, the
# transit warehouse, and another business.
RSpec.describe Inventory::LocationWarehousePairRollout do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:shubra)  { create(:branch, business: business, name: "Shubra", branch_type: "sales") }
  let!(:tera)    { create(:branch, business: business, name: "Tera", branch_type: "sales") }
  let!(:nasr)    { create(:branch, business: business, name: "Nasr", branch_type: "sales") }
  let!(:wash)    { create(:branch, business: business, name: "Wash", branch_type: "laundry") }
  let!(:store)   { create(:branch, business: business, name: "Store", branch_type: "warehouse") }
  let!(:hq)      { create(:branch, business: business, name: "HQ", branch_type: "headquarters") }
  let!(:shubra_wh) { branch_warehouse_for(shubra, name: "Shubra – المخزن") }
  let!(:tera_wh)   { branch_warehouse_for(tera, name: "Tera – المخزن") }
  let!(:nasr_wh)   { branch_warehouse_for(nasr, name: "Nasr – المخزن") }
  let!(:main)      { business.warehouses.create!(name: "Main", kind: "central") }
  let!(:wash_wh)   { business.warehouses.create!(name: "Wash – المخزن", kind: "central") }
  let!(:spare)     { business.warehouses.create!(name: "Spare", kind: "central") }
  let!(:transit)   { Inventory::TransitWarehouse.for!(business, actor: owner) }
  let!(:foreign_location)  { create(:branch, business: other, name: "Foreign", branch_type: "sales") }
  let!(:foreign_warehouse) { other.warehouses.create!(name: "Foreign store", kind: "central") }
  let!(:product) { business.products.create!(name: "Soap", sku: "S-1", initial_cost_price: 1, average_cost_price: 1) }

  before do
    link = Inventory::LocationWarehouseAssociation.new(actor: owner)
    expect(link.call(branch_id: store.id, warehouse_id: main.id)).to be_ok   # like #1 → Location 7
    expect(link.call(branch_id: wash.id, warehouse_id: wash_wh.id)).to be_ok # like #6 → Location 6
    business.inventory_movements.create!(product: product, warehouse: shubra_wh, direction: "in", reason: "opening_balance",
                                         quantity: 12, unit_cost: 1, occurred_on: Date.current)
  end

  def rollout(pairs, manual: nil, approved: business.id.to_s, actor: User.find(owner.id))
    described_class.new(actor: actor, pairs: pairs, manual_pairs: manual, approved_business_ids: approved)
  end

  def approved_pairs = "#{shubra.id}:#{shubra_wh.id},#{tera.id}:#{tera_wh.id},#{nasr.id}:#{nasr_wh.id}"
  def snapshot = Warehouse.order(:id).map { |w| w.attributes.except("updated_at") }
  def statuses(lines) = lines.map { |l| [ l.pair.to_s, l.status ] }

  describe "#review (read-only)" do
    it "accepts the plan's own proposals and writes nothing" do
      lines = nil
      expect { lines = rollout(approved_pairs).review }.not_to change { [ snapshot, AuditLog.count, InventoryMovement.count ] }
      expect(lines.map(&:status)).to all(eq("WOULD_ASSOCIATE"))
      expect(lines.first).to have_attributes(location_name: "Shubra", warehouse_name: "Shubra – المخزن", manual: false)
    end

    it "reports a pair that is already linked as ALREADY_ASSOCIATED (idempotent)" do
      expect(rollout("#{store.id}:#{main.id}").review.sole.status).to eq("ALREADY_ASSOCIATED")
    end

    {
      "a missing location"           => -> { "999999:#{spare.id}" },
      "a missing warehouse"          => -> { "#{hq.id}:999999" },
      "another business's location"  => -> { "#{foreign_location.id}:#{spare.id}" },
      "another business's warehouse" => -> { "#{hq.id}:#{foreign_warehouse.id}" },
      "the transit warehouse"        => -> { "#{hq.id}:#{transit.id}" },
      "a warehouse linked elsewhere" => -> { "#{hq.id}:#{main.id}" },
      "a location already linked"    => -> { "#{wash.id}:#{spare.id}" },
      "a warehouse owned by another location" => -> { "#{hq.id}:#{shubra_wh.id}" },
      "a pair the plan does not propose" => -> { "#{hq.id}:#{spare.id}" }
    }.each do |label, pair|
      it "refuses #{label}, with the reason" do
        line = rollout(instance_exec(&pair)).review.sole
        expect(line.status).to eq("REFUSED")
        expect(line.reason).to be_present
      end
    end

    it "refuses an inactive warehouse" do
      spare.update!(status: "inactive")
      expect(rollout("#{hq.id}:#{spare.id}", manual: "#{hq.id}:#{spare.id}").review.sole.reason).to eq("warehouse is inactive")
    end

    it "accepts a pair the plan does not propose only when it is listed in MANUAL_PAIRS" do
      line = rollout("#{hq.id}:#{spare.id}", manual: "#{hq.id}:#{spare.id}").review.sole
      expect(line).to have_attributes(status: "WOULD_ASSOCIATE", manual: true)
    end

    it "never lets MANUAL_PAIRS override a hard rule (ownership, existing links, transit, other business)" do
      [ "#{hq.id}:#{shubra_wh.id}", "#{hq.id}:#{main.id}", "#{wash.id}:#{spare.id}", "#{hq.id}:#{transit.id}",
        "#{hq.id}:#{foreign_warehouse.id}" ].each do |pair|
        expect(rollout(pair, manual: pair).review.sole.status).to eq("REFUSED"), pair
      end
    end

    it "never matches by name (a warehouse named after a location is not proposed)" do
      named = business.warehouses.create!(name: "HQ – المخزن", kind: "central")
      expect(rollout("#{hq.id}:#{named.id}").review.sole.reason).to start_with("not the plan's proposal")
    end
  end

  describe "input validation (refused before anything is read or written)" do
    {
      "no pairs"                 => [ "", nil ],
      "a malformed pair"         => [ "3-2", nil ],
      "a non-numeric pair"       => [ "a:b", nil ],
      "a location named twice"   => [ ->(t) { "#{t.shubra.id}:#{t.shubra_wh.id},#{t.shubra.id}:#{t.spare.id}" }, nil ],
      "a warehouse named twice"  => [ ->(t) { "#{t.shubra.id}:#{t.shubra_wh.id},#{t.hq.id}:#{t.shubra_wh.id}" }, nil ],
      "manual pairs not in PAIRS" => [ ->(t) { "#{t.shubra.id}:#{t.shubra_wh.id}" }, ->(t) { "#{t.hq.id}:#{t.spare.id}" } ]
    }.each do |label, (pairs, manual)|
      it "refuses #{label}" do
        pairs  = pairs.respond_to?(:call) ? pairs.call(self) : pairs
        manual = manual.respond_to?(:call) ? manual.call(self) : manual
        expect { rollout(pairs, manual: manual) }.to raise_error(described_class::InputError)
      end
    end

    it "refuses a business that is not approved" do
      expect { rollout(approved_pairs, approved: other.id.to_s) }.to raise_error(described_class::InputError, /APPROVED_BUSINESS_IDS/)
      expect { rollout(approved_pairs, approved: "") }.to raise_error(described_class::InputError)
    end

    it "refuses an actor who does not manage locations" do
      viewer = user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_inventory)
      expect { rollout(approved_pairs, actor: viewer) }.to raise_error(Inventory::LocationWarehouseAssociationPlan::Refused)
    end
  end

  describe "#execute!" do
    it "links exactly the given pairs — only associated_branch_id changes, audited with the source" do
      before = Warehouse.order(:id).to_h { |w| [ w.id, w.attributes.except("updated_at", "associated_branch_id") ] }
      movements = InventoryMovement.order(:id).pluck(:id, :warehouse_id, :quantity)

      lines = rollout(approved_pairs).execute!

      expect(lines.map(&:status)).to all(eq("ASSOCIATED"))
      expect([ shubra_wh, tera_wh, nasr_wh ].map { _1.reload.associated_branch_id }).to eq([ shubra.id, tera.id, nasr.id ])
      expect(Warehouse.order(:id).to_h { |w| [ w.id, w.attributes.except("updated_at", "associated_branch_id") ] }).to eq(before)
      expect(spare.reload.associated_branch_id).to be_nil
      expect(InventoryMovement.order(:id).pluck(:id, :warehouse_id, :quantity)).to eq(movements)

      entries = AuditLog.where(action: "associate_location", auditable_id: [ shubra_wh.id, tera_wh.id, nasr_wh.id ])
      expect(entries.count).to eq(3)
      expect(entries.map(&:actor_id).uniq).to eq([ owner.id ])
      expect(entries.map { _1.metadata["source"] }.uniq).to eq([ "rollout_pairs" ])
    end

    it "is idempotent: a second run links nothing and writes no audit entry" do
      rollout(approved_pairs).execute!
      expect { @lines = rollout(approved_pairs).execute! }.not_to change { [ snapshot, AuditLog.count ] }
      expect(@lines.map(&:status)).to all(eq("ALREADY_ASSOCIATED"))
    end

    it "writes nothing at all when any pair is refused — not even the valid ones" do
      pairs = "#{approved_pairs},#{hq.id}:#{spare.id}"
      error = nil
      expect { rollout(pairs).execute! }.to raise_error(described_class::BatchFailed) { error = _1 }
      expect(error.lines.map(&:status)).to eq(%w[NOT_WRITTEN NOT_WRITTEN NOT_WRITTEN REFUSED])
      expect(Warehouse.where(id: [ shubra_wh.id, tera_wh.id, nasr_wh.id ]).pluck(:associated_branch_id)).to all(be_nil)
      expect(AuditLog.where(action: "associate_location", auditable_id: [ shubra_wh.id, tera_wh.id, nasr_wh.id ])).to be_empty
    end

    # (1) + (6): a later pair fails its locked re-check — the Location was
    # linked after the run was prepared. Nothing is written, not even the
    # earlier valid pairs, and the conflicting link is not overwritten.
    it "rolls back every pair when a later pair fails its re-check under the locks, and never overwrites the conflicting link" do
      run  = rollout("#{shubra.id}:#{shubra_wh.id},#{hq.id}:#{spare.id}", manual: "#{hq.id}:#{spare.id}")
      late = business.warehouses.create!(name: "Late", kind: "central")
      Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: hq.id, warehouse_id: late.id) # after preparation

      error = nil
      expect { run.execute! }.to raise_error(described_class::BatchFailed) { error = _1 }
      expect(statuses(error.lines)).to eq([ [ "#{shubra.id}:#{shubra_wh.id}", "NOT_WRITTEN" ], [ "#{hq.id}:#{spare.id}", "REFUSED" ] ])
      expect(error.lines.last.reason).to match(/already linked .* never overwritten/)
      expect(shubra_wh.reload.associated_branch_id).to be_nil
      expect(spare.reload.associated_branch_id).to be_nil
      expect(late.reload.associated_branch_id).to eq(hq.id)
    end

    # (1): a later pair fails while being written, after an earlier pair was
    # already linked inside the batch — that earlier link is rolled back too.
    it "rolls back earlier links when a later pair's association fails" do
      calls = 0
      allow_any_instance_of(Inventory::LocationWarehouseAssociation).to receive(:call).and_wrap_original do |original, **kwargs|
        calls += 1
        calls == 2 ? Inventory::LocationWarehouseAssociation::Result.new(ok: false, code: :invalid, error: "boom") : original.call(**kwargs)
      end

      expect { rollout(approved_pairs).execute! }.to raise_error(described_class::BatchFailed, /failed \(boom\) — the whole batch was rolled back/)
      expect(calls).to eq(2)
      expect(Warehouse.where(id: [ shubra_wh.id, tera_wh.id, nasr_wh.id ]).pluck(:associated_branch_id)).to all(be_nil)
      expect(AuditLog.where(action: "associate_location", auditable_id: shubra_wh.id)).to be_empty
    end

    # (3)
    it "leaves no association and no audit row when an audit write fails mid-batch" do
      fail_audit_writes!(:associate_location, skip: 1) # the first pair's entry is written, the second's fails
      error = nil
      expect { rollout(approved_pairs).execute! }.to raise_error(described_class::BatchFailed) { error = _1 }
      expect(error.lines.map(&:status)).to eq(%w[NOT_WRITTEN FAILED NOT_WRITTEN])
      expect(Warehouse.where(id: [ shubra_wh.id, tera_wh.id, nasr_wh.id ]).pluck(:associated_branch_id)).to all(be_nil)
      expect(AuditLog.where(action: "associate_location", auditable_id: [ shubra_wh.id, tera_wh.id, nasr_wh.id ])).to be_empty
    end

    describe "the actor losing manage_branches (4)" do
      let(:manager) { user_with_stock_permissions(business, :manage_branches) }

      def revoke!(user)
        role = PermissionRole.find(user.permission_role_id)
        role.update_columns(permissions: role.permissions - %w[manage_branches])
      end

      it "before the batch starts: reports an already-linked pair as ALREADY_ASSOCIATED, not NOT_WRITTEN (N2)" do
        Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: shubra.id, warehouse_id: shubra_wh.id)
        run = rollout(approved_pairs, actor: User.find(manager.id))
        revoke!(manager)
        error = nil
        expect { run.execute! }.to raise_error(described_class::BatchFailed) { error = _1 }
        expect(error.lines.map(&:status)).to eq(%w[ALREADY_ASSOCIATED NOT_WRITTEN NOT_WRITTEN])
        expect(error.lines.last.reason).to eq("actor not authorized")
        expect(Warehouse.where(id: [ tera_wh.id, nasr_wh.id ]).pluck(:associated_branch_id)).to all(be_nil)
      end

      it "before the batch starts: nothing written, a clean BatchFailed" do
        run = rollout(approved_pairs, actor: User.find(manager.id))
        revoke!(manager)
        expect { run.execute! }.to raise_error(described_class::BatchFailed, /no longer an active user who manages locations/)
        expect(Warehouse.where.not(associated_branch_id: nil).pluck(:id)).to contain_exactly(main.id, wash_wh.id)
      end

      it "between two pairs: the earlier link is rolled back too" do
        run   = rollout(approved_pairs, actor: User.find(manager.id))
        calls = 0
        allow_any_instance_of(Inventory::LocationWarehouseAssociation).to receive(:call).and_wrap_original do |original, **kwargs|
          calls += 1
          result = original.call(**kwargs)
          revoke!(manager) if calls == 1 # permission removed right after the first link
          result
        end

        error = nil
        expect { run.execute! }.to raise_error(described_class::BatchFailed) { error = _1 }
        expect(error.lines.map(&:status)).to eq(%w[NOT_WRITTEN FAILED NOT_WRITTEN])
        expect(Warehouse.where(id: [ shubra_wh.id, tera_wh.id, nasr_wh.id ]).pluck(:associated_branch_id)).to all(be_nil)
        expect(AuditLog.where(action: "associate_location", auditable_id: [ shubra_wh.id, tera_wh.id, nasr_wh.id ])).to be_empty
      end
    end

    it "lets an unexpected error propagate, after rolling back every pair" do
      calls = 0
      allow_any_instance_of(Inventory::LocationWarehouseAssociation).to receive(:call).and_wrap_original do |original, **kwargs|
        calls += 1
        raise "connection hiccup" if calls == 2

        original.call(**kwargs)
      end
      expect { rollout(approved_pairs).execute! }.to raise_error(RuntimeError, "connection hiccup")
      expect(Warehouse.where(id: [ shubra_wh.id, tera_wh.id, nasr_wh.id ]).pluck(:associated_branch_id)).to all(be_nil)
    end

    # (7)
    it "refuses to join a transaction the caller opened (its rollback would be swallowed)" do
      run = rollout(approved_pairs)
      expect do
        ActiveRecord::Base.transaction { run.execute! }
      end.to raise_error(described_class::InputError, /inside a transaction opened by the caller/)
      expect(Warehouse.where(id: [ shubra_wh.id, tera_wh.id, nasr_wh.id ]).pluck(:associated_branch_id)).to all(be_nil)
    end

    it "reports an already-linked pair as ALREADY_ASSOCIATED even when the batch is rolled back (N1)" do
      Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: shubra.id, warehouse_id: shubra_wh.id)
      error = nil
      expect { rollout("#{shubra.id}:#{shubra_wh.id},#{tera.id}:#{tera_wh.id},#{hq.id}:#{spare.id}").execute! }
        .to raise_error(described_class::BatchFailed) { error = _1 }
      expect(error.lines.map(&:status)).to eq(%w[ALREADY_ASSOCIATED NOT_WRITTEN REFUSED])
      expect(shubra_wh.reload.associated_branch_id).to eq(shubra.id) # untouched
      expect(tera_wh.reload.associated_branch_id).to be_nil
    end

    # (5)
    it "links the new pairs and leaves an already-correct pair untouched in the same batch" do
      Inventory::LocationWarehouseAssociation.new(actor: owner).call(branch_id: shubra.id, warehouse_id: shubra_wh.id)
      audits = AuditLog.where(action: "associate_location").count
      lines = rollout(approved_pairs).execute!
      expect(lines.map(&:status)).to eq(%w[ALREADY_ASSOCIATED ASSOCIATED ASSOCIATED])
      expect(AuditLog.where(action: "associate_location").count).to eq(audits + 2)
    end

    it "keeps an association that existed before (store / main and wash untouched)" do
      rollout(approved_pairs).execute!
      expect(main.reload.associated_branch_id).to eq(store.id)
      expect(wash_wh.reload.associated_branch_id).to eq(wash.id)
    end
  end

  describe "the rake task inventory:location_warehouses:apply" do
    before(:all) do
      Rails.application.load_tasks if Rake::Task.tasks.none? { |t| t.name == "inventory:location_warehouses:apply" }
    end

    def run_task(env)
      env.each { |k, v| ENV[k] = v }
      Rake::Task["inventory:location_warehouses:apply"].reenable
      capture = StringIO.new
      $stdout = capture
      Rake::Task["inventory:location_warehouses:apply"].invoke
      capture.string
    ensure
      $stdout = STDOUT
      env.each_key { |k| ENV.delete(k) }
    end

    def base_env = { "ACTOR_ID" => owner.id.to_s, "APPROVED_BUSINESS_IDS" => business.id.to_s, "PAIRS" => approved_pairs }

    it "is a dry run without EXECUTE=1: prints every pair's review and writes nothing" do
      output = nil
      expect { output = run_task(base_env) }.not_to change { [ snapshot, AuditLog.count ] }
      expect(output).to include("WOULD_ASSOCIATE", "Shubra – المخزن", "DRY RUN — nothing was written")
      expect(output.scan("WOULD_ASSOCIATE").size).to eq(3)
    end

    it "links the pairs with EXECUTE=1" do
      output = run_task(base_env.merge("EXECUTE" => "1"))
      expect(output.scan("ASSOCIATED").size).to eq(3)
      expect(shubra_wh.reload.associated_branch_id).to eq(shubra.id)
    end

    it "exits non-zero and writes nothing when a pair is refused, in a dry run and with EXECUTE=1" do
      env = base_env.merge("PAIRS" => "#{approved_pairs},#{hq.id}:#{spare.id}")
      expect { run_task(env) }.to raise_error(SystemExit)
      expect { run_task(env.merge("EXECUTE" => "1")) }.to raise_error(SystemExit)
      expect(Warehouse.where.not(associated_branch_id: nil).pluck(:id)).to contain_exactly(main.id, wash_wh.id)
    end

    it "reports an unexpected error with a non-zero exit after rolling everything back" do
      allow_any_instance_of(Inventory::LocationWarehouseAssociation).to receive(:call).and_raise("connection hiccup")
      allow(Rails.error).to receive(:report)
      expect { run_task(base_env.merge("EXECUTE" => "1")) }.to raise_error(SystemExit) { expect(_1.status).not_to eq(0) }
      expect(Rails.error).to have_received(:report).with(an_instance_of(RuntimeError), hash_including(handled: true))
      expect(shubra_wh.reload.associated_branch_id).to be_nil
    end

    it "exits non-zero and writes nothing when the batch is rolled back" do
      manager = user_with_stock_permissions(business, :manage_branches)
      allow_any_instance_of(Inventory::LocationWarehouseAssociation).to receive(:call).and_wrap_original do |original, **kwargs|
        result = original.call(**kwargs)
        role = PermissionRole.find(manager.permission_role_id)
        role.update_columns(permissions: role.permissions - %w[manage_branches])
        result
      end
      expect { run_task(base_env.merge("ACTOR_ID" => manager.id.to_s, "EXECUTE" => "1")) }.to raise_error(SystemExit) { expect(_1.status).not_to eq(0) }
      expect(Warehouse.where(id: [ shubra_wh.id, tera_wh.id, nasr_wh.id ]).pluck(:associated_branch_id)).to all(be_nil)
    end

    it "refuses without PAIRS, with an unapproved business, or with the retired LOCATION_IDS" do
      expect { run_task(base_env.except("PAIRS")) }.to raise_error(SystemExit)
      expect { run_task(base_env.merge("APPROVED_BUSINESS_IDS" => other.id.to_s, "EXECUTE" => "1")) }.to raise_error(SystemExit)
      expect { run_task(base_env.merge("LOCATION_IDS" => shubra.id.to_s, "EXECUTE" => "1")) }.to raise_error(SystemExit)
      expect(shubra_wh.reload.associated_branch_id).to be_nil
    end
  end

  it "is never run by a migration, initializer, job or deploy — only by the rake task" do
    callers = Dir.glob("{app,config,db,lib,bin}/**/*.{rb,rake}", base: Rails.root.to_s)
                 .reject { _1 == "app/services/inventory/location_warehouse_pair_rollout.rb" }
                 .select { |path| File.readlines(Rails.root.join(path)).reject { _1.strip.start_with?("#") }.join.include?("LocationWarehousePairRollout") }
    expect(callers).to eq(%w[lib/tasks/inventory.rake])
  end
end
