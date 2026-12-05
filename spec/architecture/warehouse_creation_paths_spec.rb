require "rails_helper"

# Warehouses are created ONLY from a Location (2026-12-03,
# docs/architecture/location-warehouse-association.md §9). This pins every
# creation path so a new one cannot appear unnoticed:
#
#   * Inventory::WarehouseManager#build_for_location — builds (never saves)
#     the warehouse of the user path; only
#     Inventory::LocationWarehouseAssociation#create_for saves it, with its
#     Location already set, under the business -> Location locks. Called
#     only by Inventory::LocationWarehouseAssociation (the Location form,
#     through OrganizationAccess::LocationWarehouse);
#   * Inventory::TransitWarehouse — the system's in-transit warehouse, never
#     associated with a location.
#
# No other application code (app/, lib/, config/) builds or inserts a Warehouse,
# and no route or API endpoint creates one directly. Specs, factories and
# db/seeds.rb (development data) are outside this rule.
RSpec.describe "Architecture: warehouse creation paths" do
  creators = {
    "app/services/inventory/warehouse_manager.rb" => "build_for_location (the Location path)",
    "app/services/inventory/transit_warehouse.rb" => "the system's in-transit warehouse"
  }
  construction = /
    \bWarehouse\.(?:new|create!?|find_or_create_by!?|create_or_find_by!?|find_or_initialize_by|insert\w*|upsert\w*)\b |
    \bwarehouses\.(?:new|build|create!?|find_or_create_by!?|create_or_find_by!?|find_or_initialize_by|insert\w*|upsert\w*)\b |
    \bbuild_warehouse\b | \bcreate_warehouse\b |
    INSERT\s+INTO\s+"?warehouses"?\b
  /xi

  sources = %w[app lib config].flat_map { |dir| Dir.glob("#{dir}/**/*.{rb,erb,rake}", base: Rails.root.to_s) }.sort

  def code_lines(path)
    File.readlines(Rails.root.join(path)).each_with_index.reject { |line, _| line.strip.start_with?("#", "<%#") }
  end

  it "only the location path and the transit warehouse construct a Warehouse" do
    hits = sources.flat_map do |path|
      code_lines(path).select { |line, _| line.match?(construction) }.map { |line, i| "#{path}:#{i + 1}: #{line.strip}" }
    end
    unexpected = hits.reject { |hit| creators.key?(hit.split(":").first) }
    expect(unexpected).to be_empty, "Warehouses are created only from a Location (WarehouseManager#build_for_location, saved by LocationWarehouseAssociation#create_for):\n#{unexpected.join("\n")}"
    expect(hits.map { _1.split(":").first }.uniq).to match_array(creators.keys)
  end

  it "WarehouseManager has no other creation method, and build_for_location writes nothing and requires a location" do
    expect(Inventory::WarehouseManager.public_instance_methods(false)).not_to include(:create, :create_for_location)
    expect(Inventory::WarehouseManager.instance_method(:build_for_location).parameters).to include([ :keyreq, :location ])
    source = File.read(Rails.root.join("app/services/inventory/warehouse_manager.rb"))
    body   = source[/def build_for_location.*?\n    end\n/m]
    expect(body).not_to match(/\.save\b|\.create!|\.create\(|\.insert|\.update\b|log_audit/)
  end

  it "only Inventory::LocationWarehouseAssociation builds the Location's warehouse" do
    callers = sources.reject { _1 == "app/services/inventory/warehouse_manager.rb" }
                     .select { |path| code_lines(path).any? { |line, _| line.include?("build_for_location") } }
    expect(callers).to eq(%w[app/services/inventory/location_warehouse_association.rb])
  end

  # R-e: a Location's warehouse is set once — no code clears or moves it.
  it "no application code clears associated_branch_id" do
    clears = sources.flat_map do |path|
      code_lines(path).select { |line, _| line.match?(/associated_branch_id(:\s*|\s*=\s*)nil\b/) && !line.match?(/\b(where|find_by|exists\?)\b/) }
                      .map { |line, i| "#{path}:#{i + 1}: #{line.strip}" }
    end
    expect(clears).to be_empty
  end

  it "no route creates a warehouse directly (the Warehouses page, the API)" do
    direct = Rails.application.routes.routes.select do |route|
      route.verb.match?(/POST|PUT|PATCH/) && route.defaults[:action] == "create" &&
        route.defaults[:controller].to_s.match?(%r{(?:\A|/)warehouses\z})
    end
    expect(direct.map { "#{_1.verb} #{_1.path.spec}" }).to be_empty
    expect(Inventory::WarehousesController.action_methods).not_to include("new", "create")
  end

  it "the transit warehouse is never associated with a location (database check)" do
    migration = File.read(Rails.root.join("db/migrate/20261203100000_add_associated_branch_to_warehouses.rb"))
    expect(migration).to include("warehouses_transit_never_associated")
  end
end
