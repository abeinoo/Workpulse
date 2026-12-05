require "rails_helper"

# Warehouse Architecture PR 5 (Phase 2): the Organization & Access contract
# OrganizationAccess::WarehouseAccessProvider — registration and delegation,
# following OrganizationAccess::MembershipProvider.
RSpec.describe OrganizationAccess::WarehouseAccessProvider do
  around do |example|
    registered = described_class.instance_variable_get(:@provider)
    example.run
  ensure
    described_class.instance_variable_set(:@provider, registered)
  end

  it "is registered with the Inventory implementation at boot" do
    expect(described_class.provider).to equal(Inventory::WarehouseAccess)
  end

  it "delegates scoped_warehouse_ids_for to the registered provider" do
    user = build_stubbed(:user)
    fake = Module.new { def self.scoped_warehouse_ids_for(user, permission:, scope:) = [ user.id, permission, scope ] }
    described_class.register(fake)

    expect(described_class.scoped_warehouse_ids_for(user, permission: "view_products", scope: "branch_warehouse"))
      .to eq([ user.id, "view_products", "branch_warehouse" ])
  end

  it "has no other operation — there is no unrestricted answer to ask for" do
    expect(described_class::OPERATIONS).to eq(%i[scoped_warehouse_ids_for])
    expect(described_class).not_to respond_to(:warehouse_ids_for)
  end

  it "refuses a provider that does not implement the contract" do
    expect { described_class.register(Module.new) }.to raise_error(ArgumentError, /scoped_warehouse_ids_for/)
  end

  it "raises — never resolves to every warehouse — when no provider is registered" do
    described_class.instance_variable_set(:@provider, nil)

    expect { described_class.scoped_warehouse_ids_for(build_stubbed(:user), permission: "view_products", scope: "branch_warehouse") }
      .to raise_error(described_class::NotRegistered)
  end
end
