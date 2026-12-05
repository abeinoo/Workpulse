require "rails_helper"

# The Stock Issue beneficiary in the UI (decision 2026-12-02): the source
# warehouse and the beneficiary branch are two separate facts. A branch
# warehouse's issue is its owner's (read-only); a central one needs an explicit
# choice — no default — of an active branch, or Unallocated with a reason. The
# server (Inventory::IssueAttribution) resolves and enforces every rule; these
# specs drive the real forms. Rollout: draft / pending central issues must name
# their beneficiary first; approved ones stay as recorded.
RSpec.describe "Stock Issue beneficiary", type: :request do
  let(:business) { create(:business) }
  let!(:owner)   { create(:user, :owner, business: business) }
  let!(:nasr)    { business.branches.create!(name: "Nasr City", active: true) }
  let!(:hq)      { business.branches.create!(name: "Head Office", active: true, branch_type: "headquarters") }
  let!(:closed)  { business.branches.create!(name: "Closed Shop", active: true).tap { |b| b.update_column(:active, false) } }
  let!(:nasr_wh) { branch_warehouse_for(nasr, name: "Nasr WH") }
  let!(:central) { business.warehouses.create!(name: "Central", kind: "central") }
  let!(:product) { business.products.create!(name: "Shampoo", sku: "SH-1", initial_cost_price: 10, average_cost_price: 10) }

  def html = Nokogiri::HTML(response.body)
  def t_b(key, **) = I18n.t("inventory.stock_issues.beneficiary.#{key}", **)
  def t_err(key, warehouse) = I18n.t("inventory.stock_issues.attribution.errors.#{key}", warehouse: warehouse.name)

  before do
    [ nasr_wh, central ].each do |warehouse|
      receipt = business.goods_receipts.build(warehouse: warehouse, received_on: Date.current)
      receipt.items.build(product: product, quantity: 20, unit_cost: 10)
      Inventory::GoodsReceiptPoster.new(receipt).call
    end
    sign_in owner
  end

  def create_issue(warehouse, **choice)
    post inventory_stock_issues_path, params: { stock_issue: {
      warehouse_id: warehouse.id, issued_on: Date.current,
      items_attributes: { "0" => { product_id: product.id, quantity: 1 } }, **choice
    } }
  end

  def unattributed(warehouse, status:, branch: nil)
    issue = business.stock_issues.build(warehouse: warehouse, branch: branch, issued_on: Date.current, created_by: owner,
                                        status: status, submitted_by: (owner unless status == :draft),
                                        submitted_at: (Time.current unless status == :draft))
    issue.items.build(product: product, quantity: 1)
    issue.save!
    issue
  end

  describe "the New Stock Issue form" do
    it "offers every active branch and an explicit Unallocated — no default, no inactive branch" do
      get new_inventory_stock_issue_path
      select = html.at_css("select[name='stock_issue[beneficiary]']")
      options = select.css("option").map { |o| [ o.text.strip, o["value"] ] }
      expect(options.first).to eq([ "— #{t_b(:choose)}", "" ])
      expect(options.map(&:first)).to include("Nasr City", "Head Office", t_b(:unallocated))
      expect(options.map(&:first)).not_to include("Closed Shop")
      expect(select.at_css("option[selected]")&.[]("value").to_s).to eq("") # nothing chosen
    end

    it "tags each warehouse with its owner, so the owner is shown read-only for a branch warehouse" do
      get new_inventory_stock_issue_path
      owners = html.css("select[name='stock_issue[warehouse_id]'] option[value!='']").to_h { |o| [ o.text, o["data-owner"] ] }
      expect(owners).to eq("Central" => "", "Nasr WH" => "Nasr City")
    end

    it "refuses a central issue without a choice, and keeps the form" do
      expect { create_issue(central) }.not_to change(StockIssue, :count)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include(CGI.escapeHTML(t_err(:beneficiary_required, central)))
    end

    it "creates a central issue for the chosen branch" do
      expect { create_issue(central, beneficiary: hq.id.to_s) }.to change(StockIssue, :count).by(1)
      expect(StockIssue.last).to have_attributes(warehouse_id: central.id, branch_id: hq.id, cost_attribution: "beneficiary")
    end

    it "creates a central Unallocated issue only with a reason" do
      expect { create_issue(central, beneficiary: "unallocated", unallocated_reason: " ") }.not_to change(StockIssue, :count)
      expect(response.body).to include(CGI.escapeHTML(t_err(:reason_required, central)))

      create_issue(central, beneficiary: "unallocated", unallocated_reason: "Head-office event")
      expect(StockIssue.last).to have_attributes(branch_id: nil, cost_attribution: "unallocated", unallocated_reason: "Head-office event")
    end

    it "refuses an inactive branch and a raw branch_id; a branch warehouse is always its owner's" do
      expect { create_issue(central, beneficiary: closed.id.to_s) }.not_to change(StockIssue, :count)
      expect { create_issue(central, branch_id: hq.id) }.not_to change(StockIssue, :count)

      create_issue(nasr_wh)
      expect(StockIssue.last).to have_attributes(branch_id: nasr.id, cost_attribution: "warehouse_owner")
      expect { create_issue(nasr_wh, beneficiary: hq.id.to_s) }.not_to change(StockIssue, :count)
      expect(response.body).to include(CGI.escapeHTML(I18n.t("inventory.stock_issues.attribution.errors.owner_fixed",
                                                              warehouse: nasr_wh.name, branch: "Nasr City")))
    end
  end

  describe "the show page, index and timeline" do
    it "shows the source, the beneficiary, its attribution and the Unallocated reason, with the choice in the timeline" do
      create_issue(central, beneficiary: "unallocated", unallocated_reason: "Head-office event")
      issue = StockIssue.last
      get inventory_stock_issue_path(issue)

      expect(html.at_css("[data-testid='stock-issue-beneficiary'] dd").text.strip).to eq(t_b(:unallocated))
      expect(html.at_css("[data-testid='stock-issue-attribution'] dd").text.strip).to eq(t_b("attributions.unallocated"))
      expect(html.at_css("[data-testid='stock-issue-unallocated-reason'] dd").text.strip).to eq("Head-office event")
      expect(response.body).to include(I18n.t("inventory.stock_issues.timeline.attributed"))
      expect(html.text).to include("#{t_b(:unallocated)} — Head-office event")
    end

    it "names the chosen branch on show and index" do
      create_issue(central, beneficiary: hq.id.to_s)
      get inventory_stock_issue_path(StockIssue.last)
      expect(html.at_css("[data-testid='stock-issue-beneficiary'] dd").text.strip).to eq("Head Office")
      expect(html.at_css("[data-testid='stock-issue-attribution'] dd").text.strip).to eq(t_b("attributions.beneficiary"))

      get inventory_stock_issues_path
      expect(html.css("[data-testid='stock-issue-row-beneficiary']").map { |e| e.text.strip }).to include("Head Office")
    end

    it "labels an issue recorded before the rules as legacy — keeping the branch it carries" do
      issue = unattributed(central, status: :approved, branch: nasr)
      get inventory_stock_issue_path(issue)
      expect(html.at_css("[data-testid='stock-issue-beneficiary'] dd").text.strip).to eq("Nasr City (#{t_b(:legacy)})")
      expect(html.at_css("[data-testid='stock-issue-attribution'] dd").text.strip).to eq(t_b("attributions.legacy"))
      expect(html.at_css("[data-testid='stock-issue-beneficiary-needed']")).to be_nil # approved: stays as recorded
    end
  end

  describe "rollout of open issues" do
    it "blocks a central draft from before the rules, explains it, and submits once the beneficiary is chosen" do
      issue = unattributed(central, status: :draft)
      get inventory_stock_issue_path(issue)
      banner = html.at_css("[data-testid='stock-issue-beneficiary-needed']")
      expect(banner.text).to include(t_b(:needed, warehouse: "Central"))
      expect(banner.at_css("a")["href"]).to eq(edit_inventory_stock_issue_path(issue))

      post submit_inventory_stock_issue_path(issue)
      expect(issue.reload).to be_draft

      patch inventory_stock_issue_path(issue), params: { lock_token: issue.lock_token, stock_issue: { beneficiary: hq.id.to_s } }
      expect(issue.reload).to have_attributes(branch_id: hq.id, cost_attribution: "beneficiary")
      post submit_inventory_stock_issue_path(issue)
      expect(issue.reload).to be_pending_approval
    end

    it "blocks approving a central pending issue from before the rules; editing returns it to draft to choose" do
      issue = unattributed(central, status: :pending_approval)
      get inventory_stock_issue_path(issue)
      expect(html.at_css("[data-testid='stock-issue-beneficiary-needed']")).to be_present

      post approve_inventory_stock_issue_path(issue) # the owner may approve their own submission
      expect(issue.reload).to be_pending_approval
      expect(flash[:alert]).to eq(t_err(:beneficiary_required, central))

      patch inventory_stock_issue_path(issue), params: { lock_token: issue.lock_token,
                                                         stock_issue: { beneficiary: "unallocated", unallocated_reason: "Shared" } }
      expect(issue.reload).to have_attributes(status: "draft", cost_attribution: "unallocated", unallocated_reason: "Shared")
    end

    it "shows no banner for a legacy draft from a branch warehouse — its owner is the beneficiary" do
      get inventory_stock_issue_path(unattributed(nasr_wh, status: :draft, branch: nasr))
      expect(html.at_css("[data-testid='stock-issue-beneficiary-needed']")).to be_nil
    end
  end

  describe "the import" do
    let(:csv) { Rack::Test::UploadedFile.new(StringIO.new("SKU,Quantity\nSH-1,2\n"), "text/csv", original_filename: "s.csv") }

    def preview(**choice)
      post preview_import_inventory_stock_issues_path, params: { warehouse_id: central.id, file: csv, **choice }
    end

    def run(**choice)
      post run_import_inventory_stock_issues_path,
           params: { warehouse_id: central.id, csv_payload: html.at_css("input[name=csv_payload]")["value"],
                     mapping: { sku: "0", quantity: "1" }, **choice }
    end

    it "offers the beneficiary on the import page" do
      get import_inventory_stock_issues_path
      expect(html.at_css("select[name='beneficiary']")).to be_present
      expect(html.at_css("textarea[name='unallocated_reason']")).to be_present
    end

    it "carries the choice through the preview to the imported issue" do
      preview(beneficiary: hq.id.to_s)
      expect(html.at_css("[data-testid='import-preview-beneficiary'] dd").text.strip).to eq("Head Office")
      expect(html.at_css("input[name='beneficiary']")["value"]).to eq(hq.id.to_s)

      expect { run(beneficiary: hq.id.to_s) }.to change(StockIssue, :count).by(1)
      expect(StockIssue.last).to have_attributes(warehouse_id: central.id, branch_id: hq.id, cost_attribution: "beneficiary")
    end

    it "refuses a central import without a choice, writing nothing" do
      preview
      expect { run }.not_to change(StockIssue, :count)
      expect(flash[:alert]).to eq(t_err(:beneficiary_required, central))
    end
  end

  describe "Quick Issue" do
    def quick_issue(warehouse, **choice)
      post inventory_quick_issue_path, params: { quick_issue: { product_id: product.id, warehouse_id: warehouse.id, quantity: 1,
                                                                 issue_reason: "internal_use", **choice } }
    end

    it "refuses a central Quick Issue without a beneficiary beside the field, then issues it for the chosen branch" do
      expect { quick_issue(central) }.not_to change(StockIssue, :count)
      expect(html.at_css("[data-testid='issue-beneficiary-error']").text.strip).to eq(t_err(:beneficiary_required, central))

      expect { quick_issue(central, beneficiary: hq.id.to_s) }.to change(StockIssue, :count).by(1)
      expect(StockIssue.last).to have_attributes(status: "issued", branch_id: hq.id, cost_attribution: "beneficiary")
      expect(StockIssue.last.inventory_movements.pluck(:branch_id)).to eq([ hq.id ])
    end

    it "attributes a branch warehouse's Quick Issue to its owner" do
      quick_issue(nasr_wh)
      expect(StockIssue.last).to have_attributes(status: "issued", branch_id: nasr.id, cost_attribution: "warehouse_owner")
    end
  end
end
