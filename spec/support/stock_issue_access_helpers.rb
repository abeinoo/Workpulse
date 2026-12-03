# Test setup for Stock Issue authorization: operation permissions (checked in
# the services) and warehouse access (Inventory::IssueWarehouseReach).
module StockIssueAccessHelpers
  # The prerequisites of the Stock Issue permissions (PermissionRole::PERMISSION_DEPENDENCIES).
  STOCK_ISSUE_BASE = %w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation view_stock_issues].freeze

  # A non-owner with exactly these permissions (plus the Stock Issue
  # prerequisites, so the role is valid).
  # Each warehouse-scopable permission gets an explicit Selected Warehouses
  # scope listing the business's current operational warehouses (or
  # `warehouses:`); restrict_to_warehouses! narrows it.
  def stock_issue_user(business, *permissions, warehouses: nil)
    role = scoped_inventory_role(business, (STOCK_ISSUE_BASE + permissions.map(&:to_s)).uniq,
                                 warehouses: warehouses, name: "Stock issue role #{SecureRandom.hex(4)}")
    create(:user, business: business).tap { |user| user.update_column(:permission_role_id, role.id) }
  end

  # The branch's own warehouse (kind "branch", as the provisioning would
  # create it). A Stock Issue from it is attributed to that branch for cost
  # (Inventory::IssueAttribution: warehouse_owner).
  def branch_warehouse_for(branch, name: nil)
    branch.business.warehouses.find_by(kind: "branch", branch_id: branch.id) ||
      branch.business.warehouses.create!(name: name || "#{branch.name} – WH", kind: "branch", branch: branch)
  end

  # Every Stock Issue operation permission.
  def all_stock_issue_permissions
    %w[create_stock_issues approve_stock_issues confirm_stock_issues cancel_stock_issues void_stock_issues]
  end
end

RSpec.configure { |config| config.include StockIssueAccessHelpers }
