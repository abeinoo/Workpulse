require "rails_helper"

# WarehousePolicy (2026-11-27): creating a warehouse needs manage_inventory —
# and grants nobody access to it (it is reachable only once selected on a
# role, or as a shift-branch warehouse). Classifying, editing and deleting
# one warehouse need manage_inventory AND that warehouse inside
# manage_inventory's own warehouse scope; no other permission's scope counts.
RSpec.describe WarehousePolicy do
  let(:business) { create(:business) }
  let(:other)    { create(:business) }
  let!(:warehouse) { business.warehouses.create!(name: "Main") }
  let!(:elsewhere) { business.warehouses.create!(name: "Elsewhere") }

  def user_with(*permissions, business: self.business, warehouses: nil)
    user_with_stock_permissions(business, *permissions, warehouses: warehouses)
  end

  def create?(user) = described_class.new(user, Warehouse).create?

  describe "#create?" do
    it "allows the owner and manage_inventory, refuses without it" do
      expect(create?(create(:user, :owner, business: business))).to be(true)
      expect(create?(user_with(*inventory_viewer_permissions, :manage_inventory))).to be(true)
      expect(create?(user_with(*inventory_viewer_permissions))).to be(false)
    end

    it "refuses a sales branch manager or an area manager through those links alone" do
      manager = user_with(*inventory_viewer_permissions)
      area    = user_with(*inventory_viewer_permissions)
      create(:branch, business: business, branch_type: "sales").tap { |b| manage_branch!(manager, b); manage_branch!(area, b) }

      expect(create?(manager)).to be(false)
      expect(create?(area)).to be(false)
    end

    it "gives new? the same answer" do
      expect(described_class.new(user_with(*inventory_viewer_permissions, :manage_inventory), Warehouse).new?).to be(true)
      expect(described_class.new(user_with(*inventory_viewer_permissions), Warehouse).new?).to be(false)
    end
  end

  describe "#classify? / #update? / #destroy? (one warehouse, manage_inventory's own scope)" do
    def allowed?(user, record = warehouse)
      policy = described_class.new(user, record)
      [ policy.classify?, policy.update?, policy.destroy? ]
    end

    it "allows the owner and manage_inventory scoped to the warehouse" do
      expect(allowed?(create(:user, :owner, business: business))).to all(be(true))
      expect(allowed?(user_with(*inventory_viewer_permissions, :manage_inventory, warehouses: [ warehouse ]))).to all(be(true))
    end

    it "refuses a warehouse outside manage_inventory's scope, even when view_inventory reaches it" do
      role = inventory_role!(business, permissions: %w[view_products view_suppliers view_warehouses view_goods_receipts view_purchase_requests view_stock_adjustments view_stock_count_reports view_stock_transfers view_stock_valuation manage_inventory])
      select_warehouses!(role, [ elsewhere ], permissions: %w[manage_inventory])
      user = create(:user, business: business).tap { |u| u.update_column(:permission_role_id, role.id) }

      expect(user.inventory_warehouse_ids(:view_products)).to include(warehouse.id)
      expect(allowed?(user)).to all(be(false))
      expect(allowed?(user, elsewhere)).to all(be(true))
    end

    it "refuses a viewer and another business's warehouse" do
      expect(allowed?(user_with(*inventory_viewer_permissions))).to all(be(false))
      foreign = other.warehouses.create!(name: "Foreign")
      expect(allowed?(user_with(*inventory_viewer_permissions, :manage_inventory), foreign)).to all(be(false))
    end
  end
end
