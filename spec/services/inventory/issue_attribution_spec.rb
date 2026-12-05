require "rails_helper"

# Inventory::IssueAttribution — the Stock Issue beneficiary rule (2026-12-02),
# and every service that resolves or re-checks it, called directly (no form).
RSpec.describe Inventory::IssueAttribution do
  let(:business)  { create(:business) }
  let(:other)     { create(:business) }
  let!(:owner)    { create(:user, :owner, business: business) }
  let!(:shop)     { create(:branch, business: business, name: "Shop") }
  let!(:hq)       { create(:branch, business: business, name: "HQ", branch_type: "headquarters") }
  let!(:closed)   { create(:branch, business: business, name: "Closed").tap { |b| b.update_column(:active, false) } }
  let!(:foreign)  { create(:branch, business: other, name: "Foreign") }
  let!(:shop_wh)  { business.warehouses.create!(name: "Shop – المخزن", kind: "branch", branch: shop) }
  let!(:central)  { business.warehouses.create!(name: "Central", kind: "central") }
  let!(:product)  { business.products.create!(name: "Soap", sku: "S-1", initial_cost_price: 2, average_cost_price: 2) }

  def resolve(warehouse, require_choice: true, **choice) = described_class.resolve(actor: owner, warehouse: warehouse, require_choice: require_choice, **choice)
  def error(code, warehouse) = I18n.t("inventory.stock_issues.attribution.errors.#{code}", warehouse: warehouse.name, branch: warehouse.owning_branch&.name)

  describe ".resolve — branch-owned source" do
    it "assigns the owner when nothing is chosen" do
      expect(resolve(shop_wh).attributes).to eq(branch_id: shop.id, cost_attribution: "warehouse_owner", unallocated_reason: nil)
    end

    it "accepts the owner named explicitly" do
      expect(resolve(shop_wh, beneficiary_branch_id: shop.id.to_s)).to be_ok
    end

    it "refuses another branch and Unallocated" do
      expect(resolve(shop_wh, beneficiary_branch_id: hq.id).error).to eq(error(:owner_fixed, shop_wh))
      expect(resolve(shop_wh, unallocated: "1", unallocated_reason: "x").error).to eq(error(:owner_not_unallocated, shop_wh))
    end
  end

  describe ".resolve — central source" do
    it "assigns an active branch of the business (any type)" do
      expect(resolve(central, beneficiary_branch_id: hq.id).attributes).to eq(branch_id: hq.id, cost_attribution: "beneficiary", unallocated_reason: nil)
    end

    it "assigns Unallocated with a (trimmed) reason" do
      expect(resolve(central, unallocated: "1", unallocated_reason: "  Shared event  ").attributes)
        .to eq(branch_id: nil, cost_attribution: "unallocated", unallocated_reason: "Shared event")
    end

    it "refuses Unallocated without a reason, both choices, and no choice" do
      expect(resolve(central, unallocated: true, unallocated_reason: " ").error).to eq(error(:reason_required, central))
      expect(resolve(central, unallocated: true, unallocated_reason: "x", beneficiary_branch_id: hq.id).error).to eq(error(:both_chosen, central))
      expect(resolve(central).error).to eq(error(:beneficiary_required, central))
    end

    it "refuses an inactive, nonexistent, other-business or malformed branch" do
      [ closed.id, 0, foreign.id, "1 OR 1=1", [ hq.id ] ].each do |id|
        expect(resolve(central, beneficiary_branch_id: id).error).to eq(error(:beneficiary_invalid, central)), id.inspect
      end
    end

    it "lets a draft wait for its choice (require_choice: false)" do
      expect(resolve(central, require_choice: false).attributes).to eq(branch_id: nil, cost_attribution: nil, unallocated_reason: nil)
    end

    it "refuses a warehouse of another business" do
      expect(described_class.resolve(actor: owner, warehouse: other.warehouses.create!(name: "X", kind: "central"),
                                     beneficiary_branch_id: hq.id)).not_to be_ok
    end
  end

  describe "the services, called directly" do
    before do
      [ central, shop_wh ].each do |warehouse|
        InventoryMovement.create!(business: business, product: product, warehouse: warehouse, direction: "in",
                                  reason: "opening_balance", quantity: 50, unit_cost: 2, occurred_on: Date.current - 1)
      end
    end

    def draft(warehouse, **attribution)
      issue = business.stock_issues.build(warehouse: warehouse, issued_on: Date.current, created_by: owner)
      issue.items.build(product: product, quantity: 1)
      result = Inventory::StockIssueDraftService.new(issue, actor: owner, attribution: attribution).call
      [ result, issue ]
    end

    def submit(issue)  = Inventory::StockIssueSubmission.new(stock_issue_id: issue.id, actor: owner).call
    def approve(issue) = Inventory::StockIssueApproval.new(stock_issue_id: issue.id, actor: approver).approve!
    def confirm(issue) = Inventory::StockIssueConfirmationService.new(stock_issue_id: issue.id, actor: approver).call

    let(:approver) { create(:user, :owner, business: business) }

    it "Draft: the owner for a branch warehouse, whatever the request says" do
      result, issue = draft(shop_wh, beneficiary_branch_id: hq.id)
      expect(result).not_to be_ok
      expect(issue.errors[:base]).to include(error(:owner_fixed, shop_wh))

      result, issue = draft(shop_wh)
      expect(result).to be_ok
      expect(issue.reload).to have_attributes(branch_id: shop.id, cost_attribution: "warehouse_owner")
    end

    it "Draft: a central issue with a beneficiary, audited with it" do
      result, issue = draft(central, beneficiary_branch_id: hq.id.to_s)
      expect(result).to be_ok
      expect(issue.reload).to have_attributes(branch_id: hq.id, cost_attribution: "beneficiary")
      expect(AuditLog.where(auditable: issue, action: "create").sole.metadata).to include("cost_attribution" => "beneficiary", "branch_id" => hq.id)
    end

    it "Draft: Unallocated stores its reason, and the reason is in the audit" do
      result, issue = draft(central, unallocated: "1", unallocated_reason: "Head-office cleaning")
      expect(result).to be_ok
      expect(issue.reload).to have_attributes(branch_id: nil, cost_attribution: "unallocated", unallocated_reason: "Head-office cleaning")
      expect(AuditLog.where(auditable: issue, action: "create").sole.metadata).to include("unallocated_reason" => "Head-office cleaning")
    end

    it "Draft: ignores a forged branch_id / cost_attribution attribute — only the resolver writes them" do
      issue = business.stock_issues.build(warehouse: central, issued_on: Date.current, created_by: owner,
                                          branch_id: hq.id, cost_attribution: "beneficiary")
      issue.items.build(product: product, quantity: 1)
      expect(Inventory::StockIssueDraftService.new(issue, actor: owner).call).to be_ok
      expect(issue.reload).to have_attributes(branch_id: nil, cost_attribution: nil) # a draft still waiting for its choice
    end

    it "Editor: moving to a branch warehouse re-attributes to its owner; a central choice can be set later" do
      _, issue = draft(central)
      editor = ->(attrs) { Inventory::StockIssueEditor.new(stock_issue_id: issue.id, actor: owner, attributes: attrs).call }

      expect(editor.(beneficiary_branch_id: hq.id.to_s)).to be_ok
      expect(issue.reload).to have_attributes(branch_id: hq.id, cost_attribution: "beneficiary")

      expect(editor.(branch_id: shop.id, cost_attribution: "unallocated")).to be_ok # forged keys are dropped
      expect(issue.reload).to have_attributes(branch_id: hq.id, cost_attribution: "beneficiary")

      expect(editor.(warehouse_id: shop_wh.id)).to be_ok
      expect(issue.reload).to have_attributes(branch_id: shop.id, cost_attribution: "warehouse_owner")

      result = editor.(beneficiary_branch_id: hq.id.to_s)
      expect(result).not_to be_ok
      expect(issue.reload.branch_id).to eq(shop.id)
    end

    it "Importer: the chosen beneficiary for the whole issue, refused when invalid" do
      importer = ->(attribution) {
        Inventory::Imports::StockIssueImporter.new(business, [ { "sku" => product.sku, "quantity" => "2" } ], warehouse: central,
                                                   user: owner, attribution: attribution)
      }
      expect { importer.(beneficiary_branch_id: closed.id).call }.to raise_error(described_class::Refused)
      result = importer.(unallocated: "1", unallocated_reason: "Annual stocktake samples").call
      expect(result.issue || result.batch.stock_issue).to have_attributes(cost_attribution: "unallocated")
    end

    it "Quick Issue: passes the beneficiary through the trusted workflow to the movements" do
      result = Inventory::StockIssueQuickIssue.new(actor: owner, product_id: product.id, quantity: 1, reason: "internal_use",
                                                   warehouse_id: central.id, attribution: { beneficiary_branch_id: hq.id.to_s }).call
      expect(result).to be_ok
      expect(result.issue.reload).to have_attributes(status: "issued", branch_id: hq.id, cost_attribution: "beneficiary")
      expect(result.issue.inventory_movements.pluck(:branch_id).uniq).to eq([ hq.id ])
    end

    it "Approval and confirmation re-check the beneficiary under the lock" do
      _, issue = draft(central, beneficiary_branch_id: hq.id.to_s)
      expect(submit(issue)).to be_ok
      hq.update_column(:active, false) # deactivated after the issue was drafted

      result = approve(issue)
      expect(result).not_to be_ok
      expect(result.error).to eq(error(:beneficiary_invalid, central))
      expect(issue.reload).to be_pending_approval

      hq.update_column(:active, true)
      expect(approve(issue)).to be_ok
      hq.update_column(:active, false)
      expect(confirm(issue)).not_to be_ok
      expect(issue.reload).to be_approved
      expect(issue.inventory_movements).to be_empty
    end

    it "keeps a legacy issue as recorded: approved before the rules, it is confirmed without an attribution" do
      legacy = business.stock_issues.build(warehouse: central, issued_on: Date.current, created_by: owner, status: "approved")
      legacy.items.build(product: product, quantity: 1)
      legacy.save!

      expect(confirm(legacy)).to be_ok
      expect(legacy.reload).to have_attributes(status: "issued", cost_attribution: nil, branch_id: nil)
    end
  end
end
