require "rails_helper"

# Warehouse Architecture — PR 3: the Inventory side of branch provisioning —
# Inventory::BranchWarehouseProvisioning (the contract implementation) and the
# narrow Inventory::WarehouseManager#provision_branch_warehouse behind it.
RSpec.describe Inventory::BranchWarehouseProvisioning do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let(:actor)    { user_with_stock_permissions(business, :manage_branches) } # no inventory permission at all
  let(:branch)   { create(:branch, business: business, name: "Shubra", branch_type: "sales") }

  def provision(target = branch, by: actor) = Branch.transaction { described_class.provision!(branch: target, actor: by) }
  def manager(by = actor) = Inventory::WarehouseManager.new(actor: by)
  def audits = AuditLog.where(auditable_type: "Warehouse", action: "create")

  it "is the registered OrganizationAccess::BranchProvisioning handler" do
    expect(OrganizationAccess::BranchProvisioning.handler).to equal(described_class)
  end

  it "creates the branch warehouse of a branch, attributed to the branch-changing user" do
    warehouse = provision

    expect(warehouse).to have_attributes(kind: "branch", branch_id: branch.id, business_id: business.id,
                                         name: "Shubra – المخزن", status: "active")
    expect(audits.sole).to have_attributes(actor_id: actor.id, auditable_id: warehouse.id)
    expect(audits.sole.metadata).to include("source" => "branch_provisioning")
  end

  it "is idempotent: a second call returns the same warehouse and writes no second audit entry" do
    first  = provision
    second = provision

    expect(second).to eq(first)
    expect(Warehouse.where(branch_id: branch.id).count).to eq(1)
    expect(audits.count).to eq(1)
  end

  it "never reuses a central warehouse, even one carrying the conventional name — it fails clearly" do
    central = business.warehouses.create!(name: "Shubra – المخزن", kind: "central")

    expect { provision }.to raise_error(OrganizationAccess::BranchProvisioning::Failed,
                                        I18n.t("inventory.warehouses.errors.name_taken", name: "Shubra – المخزن"))
    expect(central.reload).to have_attributes(kind: "central", branch_id: nil)
    expect(Warehouse.where(branch_id: branch.id)).to be_empty
  end

  it "treats a name differing only in case as taken" do
    business.warehouses.create!(name: "SHUBRA – المخزن", kind: "central")

    expect { provision }.to raise_error(OrganizationAccess::BranchProvisioning::Failed)
  end

  it "fails clearly on an inconsistent existing link and changes nothing" do
    warehouse = provision
    warehouse.update_columns(business_id: other.id) # an impossible state, forced past every validation

    expect { provision }.to raise_error(OrganizationAccess::BranchProvisioning::Failed,
                                        I18n.t("inventory.warehouses.errors.branch_warehouse_inconsistent"))
    expect(warehouse.reload).to have_attributes(business_id: other.id, branch_id: branch.id, kind: "branch")
    expect(Warehouse.where(branch_id: branch.id).count).to eq(1)
  end

  # Every branch type gets exactly one branch warehouse (2026-12-02).
  %w[laundry headquarters maintenance warehouse other].each do |type|
    it "provisions the branch warehouse of a #{type} branch, once" do
      non_sales = create(:branch, business: business, name: "Unit #{type}", branch_type: type)

      warehouse = provision(non_sales)
      expect(warehouse).to have_attributes(kind: "branch", branch_id: non_sales.id, name: "Unit #{type} – المخزن")
      expect(provision(non_sales)).to eq(warehouse)
      expect(Warehouse.where(branch_id: non_sales.id).count).to eq(1)
    end
  end

  describe "rename!" do
    def rename(target = branch) = Branch.transaction { described_class.rename!(branch: target, actor: actor) }

    it "gives the branch warehouse the branch's new name, audited" do
      warehouse = provision
      branch.update!(name: "Shubra North")

      expect(rename).to eq(warehouse)
      expect(warehouse.reload.name).to eq("Shubra North – المخزن")
      audit = AuditLog.where(auditable: warehouse, action: "rename").sole
      expect(audit).to have_attributes(actor_id: actor.id)
      expect(audit.diff).to eq(name: [ "Shubra – المخزن", "Shubra North – المخزن" ])
      expect(audit.metadata).to include("source" => "branch_rename")
    end

    it "always renames — even a warehouse whose name was changed by hand" do
      warehouse = provision
      warehouse.update!(name: "Hand-picked name")
      branch.update!(name: "Renamed")

      rename
      expect(warehouse.reload.name).to eq("Renamed – المخزن")
    end

    it "writes nothing when the name already matches, or when the branch has no warehouse" do
      provision
      expect { rename }.not_to change(AuditLog, :count)

      bare = create(:branch, business: business, name: "Bare")
      expect(rename(bare)).to be_nil
      expect(Warehouse.where(branch_id: bare.id)).to be_empty
    end

    it "fails clearly when the new name is taken, and changes nothing" do
      warehouse = provision
      business.warehouses.create!(name: "Taken – المخزن", kind: "central")
      branch.update!(name: "Taken")

      expect { rename }.to raise_error(OrganizationAccess::BranchProvisioning::Failed,
                                       I18n.t("inventory.warehouses.errors.name_taken", name: "Taken – المخزن"))
      expect(warehouse.reload.name).to eq("Shubra – المخزن")
    end
  end

  describe "release!" do
    def release(target = branch) = Branch.transaction { described_class.release!(branch: target, actor: actor, reason: "Created by mistake") }

    let(:product) { business.products.create!(name: "Soap", sku: "SOAP-1", initial_cost_price: 0, average_cost_price: 0) }

    it "deletes an empty branch warehouse, audited with the reason, and leaves Selected Warehouses lists" do
      warehouse = provision
      role = business.permission_roles.create!(name: "Scoped #{SecureRandom.hex(2)}", permissions: [])
      PermissionRoleWarehouseScope.create!(business: business, permission_role_id: role.id,
                                           permission: "view_stock_issues", warehouse: warehouse)

      release
      expect(Warehouse.exists?(warehouse.id)).to be(false)
      expect(PermissionRoleWarehouseScope.where(warehouse_id: warehouse.id)).to be_empty
      audit = AuditLog.where(auditable_type: "Warehouse", auditable_id: warehouse.id, action: "destroy").sole
      expect(audit.metadata).to include("source" => "branch_deletion", "reason" => "Created by mistake")
    end

    it "is a no-op for a branch without a warehouse" do
      expect(release).to be_nil
    end

    it "refuses a warehouse that holds stock or any inventory record, and deletes nothing" do
      warehouse = provision
      business.inventory_movements.create!(product: product, warehouse: warehouse, direction: "in", reason: "adjustment",
                                           quantity: 1, unit_cost: 1, occurred_on: Date.current)

      expect { release }.to raise_error(OrganizationAccess::BranchProvisioning::Failed, /#{I18n.t("inventory.warehouses.references.stock_on_hand")}/)
      expect(Warehouse.exists?(warehouse.id)).to be(true)
    end

    it "refuses a warehouse with history even when nothing is on hand" do
      warehouse = provision
      [ [ "in", 2 ], [ "out", 2 ] ].each do |direction, quantity|
        business.inventory_movements.create!(product: product, warehouse: warehouse, direction: direction,
                                             reason: "adjustment", quantity: quantity, unit_cost: 1, occurred_on: Date.current)
      end

      expect { release }.to raise_error(OrganizationAccess::BranchProvisioning::Failed,
                                        /#{I18n.t("inventory.warehouses.references.inventory_movements")}/)
      expect(Warehouse.exists?(warehouse.id)).to be(true)
    end
  end

  describe "Inventory::WarehouseManager#provision_branch_warehouse (not a general creation path)" do
    it "refuses a branch of another business than the actor's" do
      foreign = create(:branch, business: other, branch_type: "sales")
      result = Branch.transaction { manager.provision_branch_warehouse(branch: foreign) }

      expect(result.code).to eq(:branch_not_found)
      expect(Warehouse.count).to eq(0)
    end

    it "refuses an unsaved branch" do
      result = Branch.transaction { manager.provision_branch_warehouse(branch: business.branches.build(branch_type: "sales")) }
      expect(result.code).to eq(:branch_not_found)
    end

    it "refuses to run outside a transaction" do
      allow(Warehouse.connection).to receive(:transaction_open?).and_return(false)

      expect(manager.provision_branch_warehouse(branch: branch).code).to eq(:provisioning_outside_transaction)
      expect(Warehouse.count).to eq(0)
    end

    it "re-reads the branch under its own business -> branch locks, never trusting the in-memory record" do
      foreign = create(:branch, business: other)
      foreign.business_id = business.id # in memory only — the database still says the other business

      result = Branch.transaction { manager.provision_branch_warehouse(branch: foreign) }
      expect(result.code).to eq(:branch_not_found)
      expect(Warehouse.count).to eq(0)
    end

    it "takes the business and branch row locks itself (a no-op for a caller already holding them)" do
      sqls = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| sqls << payload[:sql] }
      Branch.transaction { manager.provision_branch_warehouse(branch: branch) }
      ActiveSupport::Notifications.unsubscribe(subscriber)

      business_lock = sqls.index { |sql| sql.include?(%(FROM "businesses")) && sql.include?("FOR NO KEY UPDATE") }
      branch_lock   = sqls.index { |sql| sql.include?(%(FROM "branches")) && sql.include?("FOR NO KEY UPDATE") }
      insert        = sqls.index { |sql| sql.start_with?(%(INSERT INTO "warehouses")) }
      expect([ business_lock, branch_lock, insert ]).to all(be_present)
      expect(business_lock).to be < branch_lock # business -> branch -> warehouse
      expect(branch_lock).to be < insert
    end

    it "accepts no kind, name or business of the caller's choosing — only the branch and a known audit source" do
      params = Inventory::WarehouseManager.instance_method(:provision_branch_warehouse).parameters
      expect(params).to eq([ [ :keyreq, :branch ], [ :key, :source ] ])
    end

    it "audits as branch_provisioning by default and as branch_backfill only when asked" do
      provision
      other = create(:branch, business: business, name: "Nasr", branch_type: "sales")
      Branch.transaction { described_class.provision!(branch: other, actor: actor, source: "branch_backfill") }

      expect(audits.order(:id).map { |a| a.metadata["source"] }).to eq(%w[branch_provisioning branch_backfill])
    end

    it "refuses an unknown audit source and writes nothing" do
      result = Branch.transaction { manager.provision_branch_warehouse(branch: branch, source: "console") }

      expect(result.code).to eq(:invalid_provisioning_source)
      expect(Warehouse.count).to eq(0)
    end

    it "rolls back only its own savepoint on refusal, leaving the caller's transaction usable" do
      business.warehouses.create!(name: "Shubra – المخزن", kind: "central")

      Branch.transaction do
        expect(manager.provision_branch_warehouse(branch: branch).code).to eq(:name_taken)
        expect(Branch.where(id: branch.id).count).to eq(1) # the connection still works
      end
    end

    # Moved here from WarehouseManager#create, which no longer creates branch
    # warehouses: the branch warehouse's uniqueness guards on its only path.
    it "translates a unique-index violation (a lost race) into a domain error and keeps one warehouse" do
      first = provision
      # Simulate the race: the existence check misses the committed warehouse
      # and the model's uniqueness pre-check is skipped, so only the index refuses.
      allow(Warehouse).to receive(:find_by).and_call_original
      allow(Warehouse).to receive(:find_by).with(branch_id: branch.id).and_return(nil)
      allow_any_instance_of(Warehouse).to receive(:valid?).and_return(true)

      result = Branch.transaction { manager.provision_branch_warehouse(branch: branch) }

      expect(result.code).to eq(:branch_already_has_warehouse)
      expect(result.error).to eq(I18n.t("inventory.warehouses.errors.branch_already_has_warehouse"))
      expect(Warehouse.where(branch_id: branch.id).pluck(:id)).to eq([ first.id ])
      expect(audits.count).to eq(1)
    end

    it "is the only path that creates a branch warehouse — the ordinary creation path refuses one" do
      creator = user_with_stock_permissions(business, *inventory_viewer_permissions, :manage_inventory)
      refused = manager(creator).create(kind: "branch", name: "Shubra – المخزن", branch_id: branch.id)
      expect(refused.code).to eq(:branch_warehouse_requires_provisioning)
      expect(Warehouse.where(branch_id: branch.id)).to be_empty

      warehouse = provision
      expect(Warehouse.where(business_id: business.id, kind: "branch").pluck(:id, :branch_id)).to eq([ [ warehouse.id, branch.id ] ])
    end
  end
end
