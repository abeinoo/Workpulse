require "rails_helper"

# Every cross-domain contract (a module with its own NotRegistered) is wired by
# exactly one composition-root initializer, inside to_prepare, and has its
# handler after boot AND after the prepare callbacks re-run (a code reload).
#
# Origin: OrganizationAccess::LocationWarehouse::NotRegistered on the Location
# edit page. The registration was correct; a development server booted before
# its initializer existed never ran it (initializers run only at boot). That
# case is stopped by lib/development/stale_boot_guard.rb; this spec keeps the
# wiring itself complete.
RSpec.describe "Architecture: contract handler registration" do
  accessors = %i[handler provider providers].freeze

  contract_files = Dir.glob("app/**/*.rb", base: Rails.root.to_s)
                      .select { |path| File.read(Rails.root.join(path)).match?(/^\s*class NotRegistered < StandardError/) }
                      .sort
                      .freeze

  contract_name = ->(path) { path.delete_prefix("app/services/").delete_prefix("app/").delete_suffix(".rb").camelize }

  initializers = Dir.glob("config/initializers/*.rb", base: Rails.root.to_s).to_h do |path|
    [ path, File.read(Rails.root.join(path)) ]
  end.freeze

  it "finds every contract (the 20 of Dec 2026, LocationWarehouse included)" do
    expect(contract_files.size).to be >= 20
    expect(contract_files).to include("app/services/organization_access/location_warehouse.rb")
  end

  contract_files.each do |path|
    name = contract_name.call(path)

    describe name do
      let(:contract) { name.constantize }
      let(:accessor) { accessors.find { |a| contract.respond_to?(a) } }

      it "is wired by exactly one initializer, inside to_prepare" do
        roots = initializers.select { |_, source| source.match?(/\b#{Regexp.escape(name)}\.register\(/) }
        expect(roots.keys.size).to eq(1), "#{name}.register( found in #{roots.keys.inspect}"
        expect(roots.values.first).to match(/config\.to_prepare do\s.*#{Regexp.escape(name)}\.register\(/m)
      end

      it "has its handler after boot" do
        expect(accessor).to be_present
        expect(Array(contract.public_send(accessor))).to all(be_present)
      end

      it "registers it again when the prepare callbacks re-run (a code reload)" do
        ivar   = :"@#{accessor}"
        before = contract.instance_variable_get(ivar)
        contract.instance_variable_set(ivar, nil)
        expect { contract.public_send(accessor) }.to raise_error(contract::NotRegistered)

        Rails.application.reloader.prepare!

        expect(contract.public_send(accessor)).to eq(before)
      ensure
        contract.instance_variable_set(ivar, before)
      end
    end
  end

  it "wires the Location warehouse contract to Inventory's implementation, which answers every operation" do
    expect(OrganizationAccess::LocationWarehouse.handler).to eq(Inventory::LocationWarehouseAssociation)
    OrganizationAccess::LocationWarehouse::OPERATIONS.each do |operation|
      expect(Inventory::LocationWarehouseAssociation).to respond_to(operation)
    end
  end
end
