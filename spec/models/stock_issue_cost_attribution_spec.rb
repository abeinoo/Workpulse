require "rails_helper"

# Stock Issue cost attribution (2026-12-02): the schema and its guards, at the
# model level AND independently in the database (a write that skips
# validations is still refused). Legacy rows (cost_attribution NULL) stay valid.
RSpec.describe "Stock issue cost attribution — schema and guards" do
  let(:business)   { create(:business) }
  let!(:shop)       { create(:branch, business: business, name: "Shop") }
  let!(:hq)         { create(:branch, business: business, name: "HQ", branch_type: "headquarters") }
  let!(:shop_wh)    { business.warehouses.create!(name: "Shop – المخزن", kind: "branch", branch: shop) }
  let!(:central)    { business.warehouses.create!(name: "Central", kind: "central") }
  let!(:product)    { business.products.create!(name: "Soap", sku: "S-1", initial_cost_price: 2, average_cost_price: 2) }

  def build_issue(warehouse:, **attrs)
    business.stock_issues.build(warehouse: warehouse, issued_on: Date.current, **attrs).tap do |issue|
      issue.items.build(product: product, quantity: 1)
    end
  end

  before do
    [ central, shop_wh ].each do |warehouse|
      InventoryMovement.create!(business: business, product: product, warehouse: warehouse, direction: "in",
                                reason: "opening_balance", quantity: 10, unit_cost: 2, occurred_on: Date.current - 1)
    end
  end

  def db_refuses(&block)
    expect { ActiveRecord::Base.transaction(requires_new: true, &block) }.to raise_error(ActiveRecord::StatementInvalid)
  end

  describe "model validations" do
    it "keeps a legacy issue (no attribution) valid" do
      expect(build_issue(warehouse: central)).to be_valid
    end

    it "accepts the three attributions in their shapes" do
      expect(build_issue(warehouse: shop_wh, branch: shop, cost_attribution: "warehouse_owner")).to be_valid
      expect(build_issue(warehouse: central, branch: hq, cost_attribution: "beneficiary")).to be_valid
      expect(build_issue(warehouse: central, cost_attribution: "unallocated", unallocated_reason: "Head office cleaning")).to be_valid
    end

    it "refuses an unknown attribution" do
      issue = build_issue(warehouse: central, branch: hq, cost_attribution: "guess")
      expect(issue).not_to be_valid
      expect(issue.errors.of_kind?(:cost_attribution, :inclusion)).to be(true)
    end

    it "refuses an attributed issue without a branch, and an unallocated one with a branch or without a reason" do
      expect(build_issue(warehouse: central, cost_attribution: "beneficiary").tap(&:valid?).errors.of_kind?(:branch_id, :blank)).to be(true)
      expect(build_issue(warehouse: central, branch: hq, cost_attribution: "unallocated", unallocated_reason: "x")
               .tap(&:valid?).errors.of_kind?(:branch_id, :present)).to be(true)
      expect(build_issue(warehouse: central, cost_attribution: "unallocated", unallocated_reason: "  ")
               .tap(&:valid?).errors.of_kind?(:unallocated_reason, :blank)).to be(true)
    end

    it "refuses a reason on anything but an unallocated issue" do
      issue = build_issue(warehouse: central, branch: hq, cost_attribution: "beneficiary", unallocated_reason: "why")
      expect(issue).not_to be_valid
      expect(issue.errors.of_kind?(:unallocated_reason, :present)).to be(true)
    end

    it "freezes branch, attribution and reason once issued — legacy issues included" do
      issued = build_issue(warehouse: central, branch: hq, cost_attribution: "beneficiary")
      approve_and_post_stock_issue(issued).tap { |result| expect(result).to be_ok }
      issued.reload

      issued.assign_attributes(branch: shop)
      expect(issued).not_to be_valid
      expect(issued.errors.of_kind?(:branch_id, :immutable)).to be(true)

      legacy = build_issue(warehouse: central)
      approve_and_post_stock_issue(legacy).tap { |result| expect(result).to be_ok }
      legacy.reload.assign_attributes(cost_attribution: "unallocated", unallocated_reason: "back-fill")
      expect(legacy).not_to be_valid # history is never rewritten into the new model
    end

    it "lets a draft change its attribution (before it is issued)" do
      draft = build_issue(warehouse: central, branch: hq, cost_attribution: "beneficiary").tap(&:save!)
      draft.assign_attributes(branch: nil, cost_attribution: "unallocated", unallocated_reason: "Shared event")
      expect(draft.save).to be(true)
    end
  end

  describe "database guards (validations skipped)" do
    let!(:draft) { build_issue(warehouse: central).tap(&:save!) }

    it "refuses unknown values and wrong shapes" do
      db_refuses { draft.update_columns(cost_attribution: "guess", branch_id: hq.id) }
      db_refuses { draft.update_columns(cost_attribution: "beneficiary", branch_id: nil) }
      db_refuses { draft.update_columns(cost_attribution: "unallocated", branch_id: hq.id, unallocated_reason: "x") }
      db_refuses { draft.update_columns(cost_attribution: "unallocated", unallocated_reason: " ") }
      db_refuses { draft.update_columns(unallocated_reason: "stray reason") }
    end

    it "ties warehouse_owner to the source branch warehouse's own branch, and keeps branch warehouses off the other kinds" do
      db_refuses { draft.update_columns(cost_attribution: "warehouse_owner", branch_id: hq.id) } # central source
      owned = build_issue(warehouse: shop_wh).tap(&:save!)
      db_refuses { owned.update_columns(cost_attribution: "warehouse_owner", branch_id: hq.id) } # not the owner
      db_refuses { owned.update_columns(cost_attribution: "beneficiary", branch_id: hq.id) }
      db_refuses { owned.update_columns(cost_attribution: "unallocated", branch_id: nil, unallocated_reason: "x") }

      expect { owned.update_columns(cost_attribution: "warehouse_owner", branch_id: shop.id) }.not_to raise_error
      expect { draft.update_columns(cost_attribution: "beneficiary", branch_id: hq.id) }.not_to raise_error
    end

    it "freezes the attribution of an issued issue" do
      issued = build_issue(warehouse: central, branch: hq, cost_attribution: "beneficiary")
      approve_and_post_stock_issue(issued).tap { |result| expect(result).to be_ok }

      db_refuses { issued.update_columns(branch_id: shop.id) }
      db_refuses { issued.update_columns(cost_attribution: "unallocated", branch_id: nil, unallocated_reason: "x") }
      expect { issued.update_columns(notes: "still editable") }.not_to raise_error
    end

    it "freezes a movement's branch attribution" do
      issued = build_issue(warehouse: central, branch: hq, cost_attribution: "beneficiary")
      approve_and_post_stock_issue(issued).tap { |result| expect(result).to be_ok }
      movement = issued.inventory_movements.sole
      expect(movement.branch_id).to eq(hq.id) # copied from the issue at posting

      db_refuses { movement.update_columns(branch_id: shop.id) }
      movement.reload.branch_id = shop.id # update_columns keeps the refused value in memory
      expect(movement).not_to be_valid
      expect(movement.errors.of_kind?(:branch_id, :immutable)).to be(true)
    end
  end
end
