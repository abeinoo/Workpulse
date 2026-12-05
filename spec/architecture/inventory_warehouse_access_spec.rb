require "rails_helper"

# Inventory warehouse access has ONE source of truth (approved 2026-11-27):
# the explicit warehouse scope of each inventory permission on a role
# (Branch Warehouse or Selected Warehouses). These pins keep the retired
# system — the legacy / fail-closed modes, employee warehouse assignments,
# access_all_warehouses / manage_warehouse_access, Default / All Warehouses —
# from coming back, and keep every warehouse check naming the permission
# whose scope it resolves.
RSpec.describe "Architecture: inventory warehouse access has one source of truth" do
  def source_files
    (Dir.glob(Rails.root.join("{app,lib,config}/**/*.{rb,erb,rake}")) + [ Rails.root.join("db/seeds.rb").to_s ])
      .map { |f| f.delete_prefix("#{Rails.root}/") }.sort
  end

  # Code lines only: full-line Ruby / ERB comments are ignored.
  def code_matches(pattern, files = source_files)
    files.flat_map do |path|
      File.readlines(Rails.root.join(path)).each_with_index.filter_map do |line, index|
        next if line.strip.start_with?("#", "<%#")

        "#{path}:#{index + 1}: #{line.strip}" if line.match?(pattern)
      end
    end
  end

  RETIRED = /
    \bunscoped_inventory_warehouse_ids\b | \bfail_closed_inventory_warehouse_ids\b
    | \bwarehouse_access_fail_closed\b | \bWAREHOUSE_ACCESS_FAIL_CLOSED_SETTING\b
    | \bWarehouseAccessMode\b | \bassign_warehouse_access_mode\b
    | \bWarehouseAccessReport\b | \bwarehouse_access_report\b
    | \baccess_all_warehouses\b | \bmanage_warehouse_access\b
    | \bwarehouse_scoped\? | \bwarehouse_ids_for\(user\)
    | ["']all_warehouses["'] | \bInventoryAccessScope\b
  /x

  # The one allowed mention: PermissionRole::RETIRED_PERMISSIONS names the two
  # retired permission keys so that every role save drops them (2026-11-28).
  RETIREMENT_LIST = /\Aapp\/models\/organization_access\/permission_role\.rb:\d+: RETIRED_PERMISSIONS = %w\[/

  it "names nothing of the retired warehouse access system (except the list that strips its keys from roles)" do
    matches = code_matches(RETIRED)
    expect(matches.reject { _1.match?(RETIREMENT_LIST) }).to be_empty
    expect(matches.count { _1.match?(RETIREMENT_LIST) }).to be <= 1
    expect(PermissionRole::ALL_PERMISSIONS & %w[access_all_warehouses manage_warehouse_access]).to be_empty
  end

  it "has every inventory_warehouse_ids call name its permission(s)" do
    calls = code_matches(/\binventory_warehouse_ids\b/).reject { |line| line.include?("def inventory_warehouse_ids") }
    unnamed = calls.reject { |line| line.match?(/\binventory_warehouse_ids\(\s*[^\s)]/) }
    expect(unnamed).to be_empty, "Name the permission(s) the check is about:\n#{unnamed.join("\n")}"
  end

  it "has every accessible_warehouses / accessible_warehouse_ids call name its permission(s)" do
    calls = code_matches(/\baccessible_warehouse(s|_ids)\b/)
            .reject { |line| line.match?(/def accessible_warehouse|helper_method :accessible_warehouse/) }
    unnamed = calls.reject { |line| line.match?(/\baccessible_warehouse(s|_ids)\(\s*[^\s)]/) }
    expect(unnamed).to be_empty, "Name the permission(s) the warehouse list is about:\n#{unnamed.join("\n")}"
  end

  it "refuses an unnamed warehouse check at runtime too" do
    owner = build_stubbed(:user)
    expect { owner.inventory_warehouse_ids }.to raise_error(ArgumentError)
    expect { Inventory::WarehouseReach.permits?(owner, 1, permissions: []) }.to raise_error(ArgumentError)
  end

  it "offers exactly the two explicit scopes, and the provider has no unrestricted answer" do
    expect(PermissionRole::WAREHOUSE_SCOPE_OPTIONS).to eq(%w[branch_warehouse selected_warehouses])
    expect(OrganizationAccess::WarehouseAccessProvider::OPERATIONS).to eq(%i[scoped_warehouse_ids_for])
    expect(PermissionRole::ALL_PERMISSIONS).not_to include("access_all_warehouses", "manage_warehouse_access")
  end

  it "grants owners and nobody else every warehouse, in one place" do
    nil_answers = code_matches(/return nil if owner\?/, [ "app/models/user.rb" ])
    expect(nil_answers.size).to eq(1)
  end
end
